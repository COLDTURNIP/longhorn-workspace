// test_case_diff reports the existing declarations of a Go test file that a
// change modified or removed, for skill://check-test-diff.
//
// Usage: go run test_case_diff.go <base-file> <head-file>
//
// It parses both versions and compares each top-level declaration of the base
// (a function, a method, a type, a variable, or a constant) with the
// declaration of the same name in the head. Positions and comments are not
// compared. These changes are additions, not modifications:
//   - a new declaration;
//   - a new import, and an import that moved to another place or group with
//     the same name and path;
//   - a new element of a slice, array, or map literal whose type is written
//     out, such as a new row of a test table, when every element of the base
//     stays unchanged and in the same order.
//
// Everything else in a base declaration is a modification: a changed or
// removed element, a line added inside an existing row, a changed runner or
// helper. A removed or renamed import is a modification too.
//
// Output, one modification per line:
//
//	<head-file>: <declaration>: changed
//	<head-file>: <declaration>: removed
//	<head-file>: import <name> <path>: removed or renamed
//
// Exit status: 0 no modification, 1 at least one modification, 2 usage or
// parse error.
package main

import (
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"os"
	"reflect"
	"strconv"
)

func main() {
	if len(os.Args) != 3 {
		fmt.Fprintln(os.Stderr, "usage: go run test_case_diff.go <base-file> <head-file>")
		os.Exit(2)
	}
	base, err := parse(os.Args[1])
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
	head, err := parse(os.Args[2])
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}

	findings := compareImports(base, head)
	findings = append(findings, compareDecls(base, head)...)
	for _, f := range findings {
		fmt.Printf("%s: %s\n", os.Args[2], f)
	}
	if len(findings) > 0 {
		os.Exit(1)
	}
}

func parse(path string) (*ast.File, error) {
	return parser.ParseFile(token.NewFileSet(), path, nil, parser.SkipObjectResolution)
}

func importKey(spec *ast.ImportSpec) string {
	name := ""
	if spec.Name != nil {
		name = spec.Name.Name
	}
	path, err := strconv.Unquote(spec.Path.Value)
	if err != nil {
		path = spec.Path.Value
	}
	return name + " " + path
}

func compareImports(base, head *ast.File) []string {
	have := map[string]bool{}
	for _, spec := range head.Imports {
		have[importKey(spec)] = true
	}
	var findings []string
	for _, spec := range base.Imports {
		if key := importKey(spec); !have[key] {
			findings = append(findings, fmt.Sprintf("import %s: removed or renamed", key))
		}
	}
	return findings
}

// decls returns the top-level declarations of f other than imports, by name.
// A name that occurs more than once (init, _) gets its index as a suffix.
func decls(f *ast.File) (map[string]ast.Node, []string) {
	nodes := map[string]ast.Node{}
	var order []string
	add := func(name string, node ast.Node) {
		key := name
		for i := 2; ; i++ {
			if _, ok := nodes[key]; !ok {
				break
			}
			key = fmt.Sprintf("%s#%d", name, i)
		}
		nodes[key] = node
		order = append(order, key)
	}
	for _, d := range f.Decls {
		switch d := d.(type) {
		case *ast.FuncDecl:
			name := "func " + d.Name.Name
			if d.Recv != nil && len(d.Recv.List) > 0 {
				name = "method " + recvType(d.Recv.List[0].Type) + "." + d.Name.Name
			}
			add(name, d)
		case *ast.GenDecl:
			if d.Tok == token.IMPORT {
				continue
			}
			for _, spec := range d.Specs {
				switch spec := spec.(type) {
				case *ast.TypeSpec:
					add("type "+spec.Name.Name, spec)
				case *ast.ValueSpec:
					for _, n := range spec.Names {
						add(d.Tok.String()+" "+n.Name, spec)
					}
				}
			}
		}
	}
	return nodes, order
}

func recvType(expr ast.Expr) string {
	switch t := expr.(type) {
	case *ast.StarExpr:
		return "*" + recvType(t.X)
	case *ast.Ident:
		return t.Name
	case *ast.IndexExpr:
		return recvType(t.X)
	case *ast.IndexListExpr:
		return recvType(t.X)
	}
	return "?"
}

func compareDecls(base, head *ast.File) []string {
	baseNodes, order := decls(base)
	headNodes, _ := decls(head)
	var findings []string
	for _, key := range order {
		h, ok := headNodes[key]
		if !ok {
			findings = append(findings, key+": removed")
			continue
		}
		if !equal(reflect.ValueOf(baseNodes[key]), reflect.ValueOf(h)) {
			findings = append(findings, key+": changed")
		}
	}
	return findings
}

var (
	posType          = reflect.TypeOf(token.Pos(0))
	commentGroupType = reflect.TypeOf(&ast.CommentGroup{})
	objectType       = reflect.TypeOf(&ast.Object{})
	scopeType        = reflect.TypeOf(&ast.Scope{})
	compositeLitType = reflect.TypeOf(&ast.CompositeLit{})
)

// equal compares two syntax trees without positions and comments. A base
// literal of a written-out slice, array, or map type is equal to a head
// literal that has the same type and the base elements, unchanged and in
// order, among more elements.
func equal(a, b reflect.Value) bool {
	if !a.IsValid() || !b.IsValid() {
		return a.IsValid() == b.IsValid()
	}
	if a.Kind() == reflect.Interface {
		if a.IsNil() || b.IsNil() {
			return a.IsNil() == b.IsNil()
		}
		a, b = a.Elem(), b.Elem()
	}
	if a.Type() != b.Type() {
		return false
	}
	switch a.Kind() {
	case reflect.Pointer:
		if a.IsNil() || b.IsNil() {
			return a.IsNil() == b.IsNil()
		}
		if a.Type() == compositeLitType {
			return equalCompositeLit(a.Interface().(*ast.CompositeLit), b.Interface().(*ast.CompositeLit))
		}
		return equal(a.Elem(), b.Elem())
	case reflect.Struct:
		for i := 0; i < a.NumField(); i++ {
			switch a.Field(i).Type() {
			case posType, commentGroupType, objectType, scopeType:
				continue
			}
			if !equal(a.Field(i), b.Field(i)) {
				return false
			}
		}
		return true
	case reflect.Slice:
		if a.Len() != b.Len() {
			return false
		}
		for i := 0; i < a.Len(); i++ {
			if !equal(a.Index(i), b.Index(i)) {
				return false
			}
		}
		return true
	case reflect.Map:
		return a.Len() == 0 && b.Len() == 0
	default:
		return a.Interface() == b.Interface()
	}
}

func equalCompositeLit(a, b *ast.CompositeLit) bool {
	if !equal(reflect.ValueOf(a.Type), reflect.ValueOf(b.Type)) || a.Incomplete != b.Incomplete {
		return false
	}
	if !isTable(a.Type) {
		return equal(reflect.ValueOf(a.Elts), reflect.ValueOf(b.Elts))
	}
	j := 0
	for _, elt := range a.Elts {
		for j < len(b.Elts) && !equal(reflect.ValueOf(elt), reflect.ValueOf(b.Elts[j])) {
			j++
		}
		if j == len(b.Elts) {
			return false
		}
		j++
	}
	return true
}

func isTable(t ast.Expr) bool {
	switch t.(type) {
	case *ast.ArrayType, *ast.MapType:
		return true
	}
	return false
}
