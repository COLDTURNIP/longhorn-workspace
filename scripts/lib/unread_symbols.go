// unread_symbols lists, for each Go package directory given, the unexported
// struct fields that no code outside test files reads, and the unexported
// functions that only test files call.
//
// Usage: go run unread_symbols.go <package-dir>...
//
// It parses every Go file of the directory, whatever its build constraints,
// and type-checks the package with an importer that returns an empty package
// for every import, so it needs no module download and no cgo header. Type
// errors are ignored: a selector on a value of a local type still resolves
// to its field.
//
// The answer is conservative; what it cannot resolve counts as a read:
//   - A plain assignment and a composite literal key are writes. Every other
//     resolved use is a read.
//   - A selector that does not resolve, such as one on a value that an
//     imported function returns, is a read of every field with that name.
//   - A struct value that is compared with == or !=, is the tag of a switch,
//     or is the key of a map has all its fields read, and so have the structs
//     and arrays inside it. reflect.DeepEqual also reads through pointers,
//     slices, and maps.
//   - Declarations of one type and field name in several files, such as one
//     file for each platform, are one field.
//
// Not reported: exported and embedded fields, fields with a struct tag, and
// methods. Not seen: a read through reflection, such as a %v format, and a
// comparison of interface values; such a field is reported.
//
// Output, one finding per line:
//
//	<file>:<line>: field <Type>.<name>: nothing outside tests reads it
//	<file>:<line>: func <name>: only tests call it
//
// Exit status: 0 done (with or without findings), 2 usage or read error.
package main

import (
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"go/types"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"
)

type stubImporter map[string]*types.Package

func (s stubImporter) Import(importPath string) (*types.Package, error) {
	if importPath == "unsafe" {
		return types.Unsafe, nil
	}
	if pkg, ok := s[importPath]; ok {
		return pkg, nil
	}
	pkg := types.NewPackage(importPath, path.Base(importPath))
	pkg.MarkComplete()
	s[importPath] = pkg
	return pkg, nil
}

func isTestFile(name string) bool { return strings.HasSuffix(name, "_test.go") }

// symbol is one field or function, with its first declaration and its uses.
type symbol struct {
	position token.Position
	uses     int // outside test files
	testUses int
}

func (s *symbol) count(inTest bool) {
	if inTest {
		s.testUses++
	} else {
		s.uses++
	}
}

func check(dir string) ([]string, error) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, err
	}
	fset := token.NewFileSet()
	byPackage := map[string][]*ast.File{}
	production := map[string]int{}
	for _, entry := range entries {
		name := entry.Name()
		if entry.IsDir() || !strings.HasSuffix(name, ".go") {
			continue
		}
		file, err := parser.ParseFile(fset, filepath.Join(dir, name), nil, parser.SkipObjectResolution)
		if err != nil {
			continue
		}
		byPackage[file.Name.Name] = append(byPackage[file.Name.Name], file)
		if !isTestFile(name) {
			production[file.Name.Name]++
		}
	}
	// The package of the directory is the one with the most non-test files.
	// An external test package (name_test) cannot see unexported names.
	pkgName, most := "", 0
	for name, count := range production {
		if count > most || (count == most && name < pkgName) {
			pkgName, most = name, count
		}
	}
	if most == 0 {
		return nil, nil
	}
	files := byPackage[pkgName]

	info := &types.Info{
		Defs:  map[*ast.Ident]types.Object{},
		Uses:  map[*ast.Ident]types.Object{},
		Types: map[ast.Expr]types.TypeAndValue{},
	}
	config := types.Config{
		Importer:                 stubImporter{},
		Error:                    func(error) {},
		FakeImportC:              true,
		DisableUnusedImportCheck: true,
	}
	_, _ = config.Check(pkgName, fset, files, info)

	inTest := func(pos token.Pos) bool { return isTestFile(fset.Position(pos).Filename) }

	fields := map[string]*symbol{}      // "Type.name" -> field
	fieldKey := map[*types.Var]string{} // declaration -> "Type.name"
	byName := map[string][]string{}     // field name -> keys
	byOwner := map[string][]string{}    // type name -> keys
	funcs := map[string]*symbol{}       // name -> function
	funcKey := map[*types.Func]string{}
	for _, file := range files {
		if inTest(file.Pos()) {
			continue
		}
		for _, decl := range file.Decls {
			function, ok := decl.(*ast.FuncDecl)
			if !ok || function.Recv != nil || ast.IsExported(function.Name.Name) {
				continue
			}
			name := function.Name.Name
			if name == "init" || name == "main" || name == "_" {
				continue
			}
			if object, ok := info.Defs[function.Name].(*types.Func); ok {
				funcKey[object] = name
				if funcs[name] == nil {
					funcs[name] = &symbol{position: fset.Position(function.Name.Pos())}
				}
			}
		}
		ast.Inspect(file, func(node ast.Node) bool {
			spec, ok := node.(*ast.TypeSpec)
			if !ok {
				return true
			}
			structType, ok := spec.Type.(*ast.StructType)
			if !ok {
				return true
			}
			for _, field := range structType.Fields.List {
				if field.Tag != nil {
					continue
				}
				for _, name := range field.Names {
					if name.Name == "_" || ast.IsExported(name.Name) {
						continue
					}
					object, ok := info.Defs[name].(*types.Var)
					if !ok {
						continue
					}
					key := spec.Name.Name + "." + name.Name
					fieldKey[object] = key
					if fields[key] == nil {
						fields[key] = &symbol{position: fset.Position(name.Pos())}
						byName[name.Name] = append(byName[name.Name], key)
						byOwner[spec.Name.Name] = append(byOwner[spec.Name.Name], key)
					}
				}
			}
			return true
		})
	}

	// Identifiers that only store a value: the left side of "=" and the keys
	// of composite literals.
	writes := map[*ast.Ident]bool{}
	for _, file := range files {
		ast.Inspect(file, func(node ast.Node) bool {
			switch n := node.(type) {
			case *ast.AssignStmt:
				if n.Tok == token.ASSIGN {
					for _, lhs := range n.Lhs {
						if selector, ok := ast.Unparen(lhs).(*ast.SelectorExpr); ok {
							writes[selector.Sel] = true
						}
					}
				}
			case *ast.CompositeLit:
				for _, element := range n.Elts {
					if pair, ok := element.(*ast.KeyValueExpr); ok {
						if key, ok := pair.Key.(*ast.Ident); ok {
							writes[key] = true
						}
					}
				}
			}
			return true
		})
	}

	for ident, object := range info.Uses {
		switch o := object.(type) {
		case *types.Var:
			if key, ok := fieldKey[o.Origin()]; ok && !writes[ident] {
				fields[key].count(inTest(ident.Pos()))
			}
		case *types.Func:
			if name, ok := funcKey[o.Origin()]; ok {
				funcs[name].count(inTest(ident.Pos()))
			}
		}
	}

	// readValue counts a read of every field of each struct that a value of
	// type t holds: the struct itself, the structs in its fields, and the
	// elements of its arrays. With deep set it also follows pointers,
	// slices, and maps, as reflect.DeepEqual does.
	var readValue func(t types.Type, deep, test bool, seen map[types.Type]bool)
	readValue = func(t types.Type, deep, test bool, seen map[types.Type]bool) {
		if t == nil || seen[t] {
			return
		}
		seen[t] = true
		switch underlying := t.Underlying().(type) {
		case *types.Struct:
			if named, ok := types.Unalias(t).(*types.Named); ok {
				for _, key := range byOwner[named.Obj().Name()] {
					fields[key].count(test)
				}
			}
			for i := 0; i < underlying.NumFields(); i++ {
				readValue(underlying.Field(i).Type(), deep, test, seen)
			}
		case *types.Array:
			readValue(underlying.Elem(), deep, test, seen)
		case *types.Pointer:
			if deep {
				readValue(underlying.Elem(), deep, test, seen)
			}
		case *types.Slice:
			if deep {
				readValue(underlying.Elem(), deep, test, seen)
			}
		case *types.Map:
			if deep {
				readValue(underlying.Key(), deep, test, seen)
				readValue(underlying.Elem(), deep, test, seen)
			}
		}
	}
	readStruct := func(t types.Type, deep, test bool) {
		readValue(t, deep, test, map[types.Type]bool{})
	}
	for _, file := range files {
		test := inTest(file.Pos())
		ast.Inspect(file, func(node ast.Node) bool {
			switch n := node.(type) {
			case *ast.SelectorExpr:
				if info.Uses[n.Sel] == nil && !writes[n.Sel] {
					for _, key := range byName[n.Sel.Name] {
						fields[key].count(test)
					}
				}
			case *ast.BinaryExpr:
				if n.Op == token.EQL || n.Op == token.NEQ {
					readStruct(info.TypeOf(n.X), false, test)
					readStruct(info.TypeOf(n.Y), false, test)
				}
			case *ast.MapType:
				readStruct(info.TypeOf(n.Key), false, test)
			case *ast.SwitchStmt:
				if n.Tag != nil {
					readStruct(info.TypeOf(n.Tag), false, test)
				}
			case *ast.CallExpr:
				if selector, ok := n.Fun.(*ast.SelectorExpr); ok && selector.Sel.Name == "DeepEqual" {
					for _, argument := range n.Args {
						readStruct(info.TypeOf(argument), true, test)
					}
				}
			}
			return true
		})
	}

	var findings []string
	for key, field := range fields {
		if field.uses == 0 {
			findings = append(findings, fmt.Sprintf("%s:%d: field %s: nothing outside tests reads it",
				field.position.Filename, field.position.Line, key))
		}
	}
	for name, function := range funcs {
		if function.uses == 0 && function.testUses > 0 {
			findings = append(findings, fmt.Sprintf("%s:%d: func %s: only tests call it",
				function.position.Filename, function.position.Line, name))
		}
	}
	return findings, nil
}

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "usage: go run unread_symbols.go <package-dir>...")
		os.Exit(2)
	}
	var all []string
	for _, dir := range os.Args[1:] {
		findings, err := check(dir)
		if err != nil {
			fmt.Fprintf(os.Stderr, "unread_symbols: %s: %v\n", dir, err)
			os.Exit(2)
		}
		all = append(all, findings...)
	}
	sort.Strings(all)
	for _, finding := range all {
		fmt.Println(finding)
	}
}
