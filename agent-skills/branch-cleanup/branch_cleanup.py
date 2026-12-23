#!/usr/bin/env python3
"""Find and delete finished branches of the repo/* checkouts.

Usage: python3 -I branch_cleanup.py [options]

Each repository under repo/ that repo/repo-list.json lists is scanned: its
local branches (jj bookmarks, or Git branches when the repository has no
.jj) and the branches of its fork (the remote 'origin').

Fork check: the remote 'origin' must have one URL, and that URL and each
push URL must be the 'origin' URL of the entry in repo-list.json. That
repository must not be the upstream repository or another repository of
the upstream owner. When the check fails, when the remote is missing or not
on GitHub, when the entry has no 'upstream', or when a jj repository is not
colocated, the script writes SKIP and touches no branch of that repository.
An entry without 'origin' has no fork: only its local branches are scanned.

Categories of a branch that can go (CANDIDATE):
  merged         a pull request from the branch is merged, and none is open
  review-done    a local copy of pull request <n>: 'pr-<n>', 'pr-<n>-<word>',
                 or '.../pr-<n>' (for example 'mergify/bp/v1.13.x/pr-<n>'),
                 and that pull request is merged or closed
  ticket-closed  no pull request from the branch is merged or open, and the
                 longhorn/longhorn issue in the branch name (the first 4 to
                 6 digit word, also 'issue-<n>') or in the 'closes' list of
                 its pull requests is closed
Other branches are KEEP. A branch is KEEP also when it has an open pull
request, when it is the key of a worktree set (worktree/<key>/) or a
'<key>-wip' branch, when it is a trunk or release branch (main, master,
v<M>.<m>.x, upstream), or when a lookup failed.

Each line also shows 'unique=<n>': the commits of the branch that no
upstream branch has, as of the last fetch of the remote 'upstream'. A
squash merge gives unique>0 for a merged branch. 'tip=pr-head' tells that
the branch is at the last commit of its pull request; 'tip=-' on a merged
branch tells that the branch has commits after its pull request.

Options:
  --workspace DIR     workspace root; default: the nearest parent of the
                      current directory with repo/repo-list.json
  --repo NAME         scan only this repository (repeatable)
  --category LIST     comma list of the categories to delete; default all
  --branch REPO:NAME  delete only these branches (repeatable)
  --delete            delete the CANDIDATE branches that the filters select,
                      local and on the fork; default is a preview
  -h, --help          show this help

Delete: the classification is done again in the same run, and a preview is
not reused. Just before each deletion, the script asks GitHub for open pull
requests from the branch again, without the search index. For a jj
repository, the steps are:
  1. 'jj bookmark untrack' for each remote other than the fork that tracks
     the bookmark (for example 'upstream'), so that the delete marks no
     deletion for that remote;
  2. 'jj bookmark track <name>@origin' when the fork branch is not tracked;
  3. 'jj bookmark delete exact:<name>';
  4. 'jj git push --remote origin -b exact:<name>'. '--deleted' is not used,
     because it also pushes the other bookmarks that are deleted locally
     and still on the fork. When jj does not know the fork branch, the
     script runs 'git push --force-with-lease' with the tip that it read,
     then 'jj git import'.
A Git repository uses 'git update-ref -d' and the same leased push. After
the pushes, other remotes with the same URL as 'origin' are fetched to
remove their stale refs.

Requires gh with GitHub access, git, and jj for jj repositories.
Exit: 0 done; 1 a SKIP, a lookup failure, a deletion failure, or a --branch
      that matches no branch (SKIP, KEEP, or ERROR lines);
      2 usage error; 3 missing prerequisite or workspace.
"""

import argparse
import json
import os
import re
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor

ISSUE_REPO = ("longhorn", "longhorn")
PROTECTED = re.compile(r"^(main|master|upstream|v\d+\.\d+\.x)$")
REVIEW = re.compile(r"(?:^|/)pr-(\d+)(?:-[a-z0-9]+)?$")
ISSUE = re.compile(r"(?:^|[-_/])(\d{4,6})(?=$|[-_/])")
GH_URL = re.compile(
    r"^(?:git@github\.com:|ssh://git@github\.com/|https://github\.com/)"
    r"([^/]+)/([^/]+?)(?:\.git)?/?$"
)
JJ = ["jj", "--no-pager", "--color=never"]
CATEGORIES = ("merged", "review-done", "ticket-closed")
PR_LIMIT = 1000
errors = 0


def fail(code, msg):
    print("ERROR: " + msg, file=sys.stderr)
    sys.exit(code)


def run(cmd, check=True):
    p = subprocess.run(cmd, capture_output=True, text=True)
    if check and p.returncode != 0:
        raise RuntimeError("%s: %s" % (" ".join(cmd), p.stderr.strip()[-300:]))
    return p.stdout


def slug(url):
    """Return (owner, name) in lower case of a GitHub URL, or None."""
    m = GH_URL.match((url or "").strip())
    return (m.group(1).lower(), m.group(2).lower()) if m else None


def jj_str(name):
    """Quote a bookmark name as a jj string literal."""
    return '"%s"' % name.replace("\\", "\\\\").replace('"', '\\"')


def find_workspace(start):
    d = os.path.abspath(start)
    while True:
        if os.path.isfile(os.path.join(d, "repo", "repo-list.json")):
            return d
        parent = os.path.dirname(d)
        if parent == d:
            return None
        d = parent


def graphql(query, **fields):
    """Run a GraphQL query. Return data; raise RuntimeError on any error
    other than NOT_FOUND."""
    cmd = ["gh", "api", "graphql", "-f", "query=" + query]
    for k, v in fields.items():
        cmd += ["-f", "%s=%s" % (k, v)]
    p = subprocess.run(cmd, capture_output=True, text=True)
    try:
        doc = json.loads(p.stdout)
    except ValueError:
        raise RuntimeError("gh api graphql: %s" % p.stderr.strip()[-300:])
    bad = [e for e in doc.get("errors") or [] if e.get("type") != "NOT_FOUND"]
    if bad or not isinstance(doc.get("data"), dict):
        raise RuntimeError("gh api graphql: %s" % (bad or p.stderr.strip()[-300:]))
    if p.returncode != 0 and not doc.get("errors"):
        raise RuntimeError("gh api graphql: %s" % p.stderr.strip()[-300:])
    return doc["data"]


def graphql_batch(owner, name, field, numbers, fields):
    """Look up issues or pull requests by number. Return {n: node or None}."""
    out = {}
    nums = sorted(set(numbers))
    for i in range(0, len(nums), 50):
        part = nums[i:i + 50]
        body = " ".join("n%d: %s(number: %d) { %s }" % (n, field, n, fields) for n in part)
        data = graphql('query { repository(owner: "%s", name: "%s") { %s } }' % (owner, name, body))
        repo = data.get("repository")
        if not isinstance(repo, dict):
            raise RuntimeError("repository %s/%s not found" % (owner, name))
        for n in part:
            out[n] = repo.get("n%d" % n)
    return out


def open_pr_owners(upstream, branch):
    """Owners of the open pull requests from a branch name, without search."""
    q = ("query($owner: String!, $name: String!, $head: String!) {"
         " repository(owner: $owner, name: $name) {"
         " pullRequests(states: OPEN, headRefName: $head, first: 100) {"
         " nodes { headRepositoryOwner { login } } } } }")
    data = graphql(q, owner=upstream[0], name=upstream[1], head=branch)
    repo = data.get("repository")
    if not isinstance(repo, dict):
        raise RuntimeError("repository %s/%s not found" % upstream)
    return {((n.get("headRepositoryOwner") or {}).get("login") or "").lower()
            for n in repo["pullRequests"]["nodes"]}


class Repo:
    def __init__(self, ws, name, cfg):
        self.name = name
        self.path = os.path.join(ws, "repo", name)
        self.jj = os.path.isdir(os.path.join(self.path, ".jj"))
        self.upstream = slug(cfg.get("upstream"))
        self.fork = slug(cfg.get("origin")) if cfg.get("origin") else None
        self.fork_ok = False
        self.aliases = []
        self.local = {}      # name -> tip commit id ("" when conflicted)
        self.remote = {}     # name -> tip commit id on the fork (ls-remote)
        self.jj_remote = {}  # name -> tracked (bool), fork refs that jj knows
        self.others = {}     # name -> remotes other than the fork that track it

    def git(self, *args, check=True):
        return run(["git", "-C", self.path] + list(args), check=check)

    def jjc(self, *args):
        return run(JJ + ["--ignore-working-copy", "-R", self.path] + list(args))

    def urls(self, remote, key="url"):
        return self.git("config", "--get-all", "remote.%s.%s" % (remote, key),
                        check=False).split()

    def check(self):
        """Return None when the repository can be used, else the reason."""
        if self.upstream is None:
            return "no GitHub 'upstream' in repo-list.json"
        if self.jj and not os.path.isdir(os.path.join(self.path, ".git")):
            return "not a colocated jj repository"
        if self.fork is None:
            return None
        urls = self.urls("origin")
        if len(urls) != 1 or slug(urls[0]) is None:
            return "remote origin is missing, not on GitHub, or has more than one URL"
        actual = slug(urls[0])
        if actual != self.fork:
            return "remote origin is %s/%s, repo-list.json has %s/%s" % (actual + self.fork)
        for u in self.urls("origin", "pushurl"):
            if slug(u) != self.fork:
                return "remote origin has the push URL %s, which is not the fork" % u
        fetch = self.git("remote", "get-url", "--all", "origin", check=False).split()
        push = self.git("remote", "get-url", "--push", "--all", "origin", check=False).split()
        if fetch != push:
            return "remote origin pushes to %s, not to its fetch URL" % " ".join(push)
        if actual == self.upstream or actual[0] == self.upstream[0]:
            return "remote origin %s/%s is not a fork" % actual
        self.fork_ok = True
        for r in self.git("remote").split():
            if r != "origin" and [slug(u) for u in self.urls(r)] == [actual]:
                self.aliases.append(r)
        return None

    def load(self):
        if self.jj:
            tpl = ('stringify(name) ++ "\\t" ++ if(remote, remote, "-") ++ "\\t" ++ present '
                   '++ "\\t" ++ if(remote, tracked, "") ++ "\\t" '
                   '++ if(present && !conflict, normal_target.commit_id(), "") ++ "\\n"')
            for line in self.jjc("bookmark", "list", "-a", "-T", tpl).splitlines():
                f = line.split("\t")
                if len(f) != 5:
                    continue
                name, remote, present, tracked, tip = f
                if remote == "-":
                    if present == "true":
                        self.local[name] = tip
                elif remote == "origin":
                    if present == "true":
                        self.jj_remote[name] = tracked == "true"
                elif remote not in ("git",) and remote not in self.aliases and tracked == "true":
                    self.others.setdefault(name, []).append(remote)
        else:
            for line in self.git("for-each-ref", "--format=%(refname:lstrip=2)\t%(objectname)",
                                 "refs/heads").splitlines():
                name, tip = line.split("\t")
                self.local[name] = tip
        if self.fork_ok:
            for line in self.git("ls-remote", "--heads", "origin").splitlines():
                tip, ref = line.split("\t")
                self.remote[ref[len("refs/heads/"):]] = tip

    def unique(self, tip):
        """Count the commits of tip that no upstream branch has, or '?'."""
        if not tip or subprocess.run(["git", "-C", self.path, "cat-file", "-e", tip],
                                     capture_output=True).returncode:
            return "?"
        return self.git("rev-list", "--count", tip, "--not", "--remotes=upstream").strip()


def ticket_numbers(branch):
    if REVIEW.search(branch):
        return set()
    m = ISSUE.search(branch)
    return {int(m.group(1))} if m else set()


def scan(ws, names):
    global errors
    cfg = json.load(open(os.path.join(ws, "repo", "repo-list.json")))
    keys = set()
    wt = os.path.join(ws, "worktree")
    if os.path.isdir(wt):
        keys = {k for k in os.listdir(wt) if os.path.isdir(os.path.join(wt, k))}
    for d in sorted(os.listdir(os.path.join(ws, "repo"))):
        p = os.path.join(ws, "repo", d)
        if d not in cfg and os.path.exists(os.path.join(p, ".git")):
            print("UNLISTED repo=%s not in repo-list.json; not scanned" % d)
    todo = []
    for name in sorted(cfg):
        if names and name not in names:
            continue
        if not isinstance(cfg[name], dict):
            continue
        r = Repo(ws, name, cfg[name])
        if os.path.exists(os.path.join(r.path, ".git")) or r.jj:
            todo.append(r)

    def load(r):
        try:
            why = r.check()
            if why:
                return "SKIP repo=%s %s" % (r.name, why)
            r.load()
        except RuntimeError as e:
            return "ERROR repo=%s %s" % (r.name, e)
        return None

    repos = []
    with ThreadPoolExecutor(max_workers=8) as pool:
        for r, msg in zip(todo, pool.map(load, todo)):
            if msg:
                print(msg)
                errors += 1
            else:
                repos.append(r)

    # Pull requests from our branches, per upstream repository.
    def pr_list(up):
        try:
            res = json.loads(run([
                "gh", "pr", "list", "--repo", "%s/%s" % up, "--author", "@me",
                "--state", "all", "--limit", str(PR_LIMIT), "--json",
                "number,headRefName,headRepositoryOwner,headRefOid,state,closingIssuesReferences"]))
        except (RuntimeError, ValueError) as e:
            return e
        if not isinstance(res, list) or len(res) >= PR_LIMIT:
            return RuntimeError("the list has %s or more pull requests; it can be cut" % PR_LIMIT)
        return res

    ups = sorted({r.upstream for r in repos})
    prs = {}
    with ThreadPoolExecutor(max_workers=8) as pool:
        for up, res in zip(ups, pool.map(pr_list, ups)):
            if isinstance(res, Exception):
                print("ERROR repo=%s/%s pull request lookup: %s" % (up + (res,)))
                prs[up] = None
                errors += 1
            else:
                prs[up] = res

    me = None
    if any(r.fork is None for r in repos):
        try:
            me = run(["gh", "api", "user", "-q", ".login"]).strip().lower() or None
        except RuntimeError as e:
            print("ERROR user lookup: %s" % e)
        if me is None:
            errors += 1

    rows = []
    want_issues, want_reviews = set(), {}
    for r in repos:
        owner = r.fork[0] if r.fork else me
        for b in sorted(set(r.local) | set(r.remote)):
            row = {"repo": r, "branch": b, "owner": owner, "prs": [], "issues": set(),
                   "review": None}
            rows.append(row)
            if PROTECTED.match(b):
                row["keep"] = "trunk or release branch"
                continue
            if b in keys or b.endswith("-wip"):
                row["keep"] = "worktree set" if b in keys else "worktree wip branch"
                continue
            if owner is None:
                row["keep"] = "user lookup failed"
                continue
            plist = prs.get(r.upstream)
            if plist is None:
                row["keep"] = "pull request lookup failed"
                continue
            for p in plist:
                if p["headRefName"] == b and \
                        ((p.get("headRepositoryOwner") or {}).get("login") or "").lower() == owner:
                    row["prs"].append(p)
                    for i in p.get("closingIssuesReferences") or []:
                        rep = i.get("repository") or {}
                        if (((rep.get("owner") or {}).get("login") or "").lower(),
                                (rep.get("name") or "").lower()) == ISSUE_REPO:
                            row["issues"].add(i["number"])
            row["issues"] |= ticket_numbers(b)
            m = REVIEW.search(b)
            if m:
                row["review"] = int(m.group(1))
                want_reviews.setdefault(r.upstream, set()).add(row["review"])
            want_issues |= row["issues"]

    issues = {}
    try:
        for n, node in graphql_batch(ISSUE_REPO[0], ISSUE_REPO[1], "issue", want_issues,
                                     "state").items():
            issues[n] = node["state"] if node else "MISSING"
    except RuntimeError as e:
        print("ERROR issue lookup: %s" % e)
        errors += 1
    reviews = {}
    for up, nums in want_reviews.items():
        try:
            for n, node in graphql_batch(up[0], up[1], "pullRequest", nums, "state").items():
                reviews[(up, n)] = node["state"] if node else "MISSING"
        except RuntimeError as e:
            print("ERROR pull request lookup %s/%s: %s" % (up + (e,)))
            errors += 1

    for row in rows:
        if "keep" in row:
            continue
        states = [p["state"] for p in row["prs"]]
        ist = [issues.get(n) for n in row["issues"]]
        if "OPEN" in states:
            row["keep"] = "open pull request"
        elif "MERGED" in states:
            row["cat"] = "merged"
        elif row["review"] is not None:
            st = reviews.get((row["repo"].upstream, row["review"]))
            if st in ("MERGED", "CLOSED"):
                row["cat"] = "review-done"
            else:
                row["keep"] = "pull request %s is %s" % (row["review"], st or "unknown")
        elif ist and None in ist:
            row["keep"] = "issue lookup failed"
        elif ist and all(s == "CLOSED" for s in ist):
            row["cat"] = "ticket-closed"
        else:
            row["keep"] = "issue open or not found" if ist else "no pull request or issue"
    return repos, rows


def describe(row):
    r, b = row["repo"], row["branch"]
    where = ",".join(w for w, d in (("local", r.local), ("origin", r.remote)) if b in d)
    prs = " ".join("#%d:%s" % (p["number"], p["state"]) for p in row["prs"]) or "-"
    tips = {t for t in (r.local.get(b), r.remote.get(b)) if t}
    heads = {p.get("headRefOid") for p in row["prs"]}
    tip = "pr-head" if tips and tips <= heads else "-"
    nums = [int(c) for c in (r.unique(t) for t in tips) if c != "?"]
    uniq = str(max(nums)) if nums else "?"
    return "repo=%s branch=%s where=%s pr=%s issues=%s unique=%s tip=%s" % (
        r.name, b, where, prs, ",".join(str(n) for n in sorted(row["issues"])) or "-", uniq, tip)


def delete(row):
    """Delete one branch locally and on the fork. Return True on success."""
    r, b = row["repo"], row["branch"]
    lease = ["git", "-C", r.path, "push", "--force-with-lease=refs/heads/%s:%s" % (b, r.remote.get(b)),
             "origin", ":refs/heads/" + b]
    steps = []
    if r.jj:
        jj = JJ + ["-R", r.path]
        pat = "exact:" + jj_str(b)
        untracked = b in r.remote and r.jj_remote.get(b) is False
        for rem in r.others.get(b, []):
            steps.append(jj + ["bookmark", "untrack", "%s@%s" % (jj_str(b), rem)])
        if untracked:
            steps.append(jj + ["bookmark", "track", "%s@origin" % jj_str(b)])
        if b in r.local or untracked:
            steps.append(jj + ["bookmark", "delete", pat])
        if b in r.remote:
            if b in r.jj_remote:
                steps.append(jj + ["git", "push", "--remote", "origin", "-b", pat])
            else:
                steps += [lease, jj + ["git", "import"]]
    else:
        if b in r.local:
            steps.append(["git", "-C", r.path, "update-ref", "-d", "refs/heads/" + b, r.local[b]])
        if b in r.remote:
            steps.append(lease)
    for cmd in steps:
        p = subprocess.run(cmd, capture_output=True, text=True)
        if p.returncode != 0:
            print("ERROR %s: %s: %s" % (describe(row), " ".join(cmd), p.stderr.strip()[-300:]))
            return False
    return True


def main():
    global errors
    ap = argparse.ArgumentParser(add_help=False)
    ap.add_argument("--workspace")
    ap.add_argument("--repo", action="append", default=[])
    ap.add_argument("--category")
    ap.add_argument("--branch", action="append", default=[])
    ap.add_argument("--delete", action="store_true")
    ap.add_argument("-h", "--help", action="store_true")
    try:
        a = ap.parse_args()
    except SystemExit:
        sys.exit(2)
    if a.help:
        print(__doc__)
        return 0
    cats = set(CATEGORIES)
    if a.category:
        cats = set(a.category.split(","))
        if not cats <= set(CATEGORIES):
            fail(2, "unknown category; use %s" % ",".join(CATEGORIES))
    picks = set()
    for x in a.branch:
        if ":" not in x:
            fail(2, "--branch takes REPO:NAME")
        picks.add(tuple(x.split(":", 1)))
    ws = a.workspace or find_workspace(os.getcwd())
    if not ws or not os.path.isfile(os.path.join(ws, "repo", "repo-list.json")):
        fail(3, "no workspace with repo/repo-list.json; use --workspace")
    listed = json.load(open(os.path.join(ws, "repo", "repo-list.json")))
    for n in a.repo:
        if n not in listed:
            fail(2, "--repo %s is not in repo-list.json" % n)
    for tool in ("gh", "git"):
        if subprocess.run(["sh", "-c", "command -v " + tool], capture_output=True).returncode:
            fail(3, tool + " is missing")
    if subprocess.run(["gh", "auth", "status", "--hostname", "github.com"],
                      capture_output=True).returncode:
        fail(3, "gh is not logged in to github.com")

    repos, rows = scan(ws, set(a.repo))
    seen = {(row["repo"].name, row["branch"]) for row in rows}
    for repo, branch in sorted(picks - seen):
        print("ERROR --branch %s:%s matches no branch" % (repo, branch))
        errors += 1
    pushed = set()
    for row in rows:
        if "keep" in row:
            print("KEEP %s reason=%s" % (describe(row), row["keep"]))
            continue
        sel = row["cat"] in cats and (not picks or (row["repo"].name, row["branch"]) in picks)
        if not a.delete or not sel:
            print("CANDIDATE %s %s" % (row["cat"], describe(row)))
            continue
        text = describe(row)
        try:
            owners = open_pr_owners(row["repo"].upstream, row["branch"])
        except RuntimeError as e:
            print("KEEP %s reason=open pull request check failed: %s" % (text, e))
            errors += 1
            continue
        if row["owner"] in owners:
            print("KEEP %s reason=open pull request (direct check)" % text)
            continue
        if delete(row):
            print("DELETED %s %s" % (row["cat"], text))
            if row["branch"] in row["repo"].remote:
                pushed.add(row["repo"])
        else:
            errors += 1
    for r in sorted(pushed, key=lambda x: x.name):
        for alias in r.aliases:
            cmd = (JJ + ["-R", r.path, "git", "fetch", "--remote", alias] if r.jj
                   else ["git", "-C", r.path, "fetch", "--prune", alias])
            p = subprocess.run(cmd, capture_output=True, text=True)
            if p.returncode != 0:
                print("ERROR repo=%s fetch %s: %s" % (r.name, alias, p.stderr.strip()[-300:]))
                errors += 1
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
