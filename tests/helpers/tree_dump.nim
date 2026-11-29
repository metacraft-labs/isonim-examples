## helpers/tree_dump.nim — a canonical text form of a `MockRenderer` tree,
## and the golden files the leaf-tree tests compare it with.
##
## The leaf-tree tests (`tests/test_*_leaf_trees.nim`) build each web or
## editor-chrome leaf on `MockRenderer` in a set of states and compare the
## tree it produces with a recorded one. They pin the trees the leaves
## produce, so a change to how a leaf is written (raw renderer calls or the
## `ui` DSL, a style as a call or as an attribute) is shown to leave every
## tag, attribute, style, text and listener where it was.
##
## The form, one line per node, indented by depth:
##
##   <tag> [name="value" ...] {prop: value; ...} on(event*count ...)
##   "text"
##
## Attributes and styles are sorted by name: `MockRenderer` keeps them in a
## hash table, which has no order a browser would show. Listeners are
## listed by event name with how many are attached, because a handler
## attached twice runs twice. Node ids are left out: they count every node
## the renderer has made, including the ones a View made and dropped.
##
## Recording: with the environment variable `RECORD_LEAF_TREES=1` a test
## writes its golden file instead of comparing with it.

import std/[algorithm, os, strutils, tables]

import isonim/testing/mock_dom

proc quoted(s: string): string =
  ## `s` as a one-line literal: newlines and quotes escaped.
  s.multiReplace(("\\", "\\\\"), ("\"", "\\\""), ("\n", "\\n"))

proc sortedPairs(t: Table[string, string]): seq[(string, string)] =
  for k, v in t: result.add (k, v)
  result.sort(proc(a, b: (string, string)): int = cmp(a[0], b[0]))

proc dumpNode(node: MockNode; depth: int; output: var string) =
  output.add repeat("  ", depth)
  if node.kind == mnkText:
    output.add "\"" & quoted(node.text) & "\"\n"
    return
  output.add "<" & node.tag & ">"
  for (k, v) in sortedPairs(node.attributes):
    output.add " " & k & "=\"" & quoted(v) & "\""
  if node.styles.len > 0:
    var parts: seq[string]
    for (k, v) in sortedPairs(node.styles): parts.add k & ": " & v
    output.add " {" & parts.join("; ") & "}"
  var events: seq[string]
  for name, handlers in node.eventListeners:
    if handlers.len > 0: events.add name & "*" & $handlers.len
  for name, handlers in node.eventHandlers:
    if handlers.len > 0: events.add name & "(ev)*" & $handlers.len
  for name, handlers in node.pointerHandlers:
    if handlers.len > 0: events.add name & "(pointer)*" & $handlers.len
  if events.len > 0:
    events.sort()
    output.add " on(" & events.join(" ") & ")"
  if node.text.len > 0:
    # An element whose text was set directly (`setTextContent` on an
    # element, not on a text node).
    output.add " text=\"" & quoted(node.text) & "\""
  output.add "\n"
  for child in node.children:
    dumpNode(child, depth + 1, output)

proc dumpTree*(node: MockNode): string =
  ## The canonical text form of the tree under `node`.
  dumpNode(node, 0, result)

type
  TreeRecord* = object
    ## The trees one test produces, in the order it produced them, each
    ## under a heading naming the state and the moment.
    text: string
    count: int

proc add*(rec: var TreeRecord; heading: string; node: MockNode) =
  rec.text.add "=== " & heading & "\n"
  rec.text.add dumpTree(node)
  inc rec.count

proc count*(rec: TreeRecord): int = rec.count

proc goldenPath*(name: string): string =
  ## Where the golden file `name` lives: `tests/leaf_trees/<name>.txt`.
  currentSourcePath().parentDir.parentDir / "leaf_trees" / (name & ".txt")

proc recording*(): bool =
  getEnv("RECORD_LEAF_TREES") == "1"

proc firstDifference*(expected, actual: string): string =
  ## A short report of where `actual` first departs from `expected`: the
  ## heading of the tree and the two lines.
  let e = expected.splitLines
  let a = actual.splitLines
  var heading = ""
  for i in 0 ..< max(e.len, a.len):
    let el = if i < e.len: e[i] else: "<end>"
    let al = if i < a.len: a[i] else: "<end>"
    if el.startsWith("=== "): heading = el
    if el != al:
      return "line " & $(i + 1) & " under " & heading & "\n  expected: " &
        el & "\n  actual:   " & al
  ""

proc compareWithGolden*(rec: TreeRecord; name: string): string =
  ## Writes the golden file when recording; otherwise returns "" when the
  ## trees are the recorded ones, and where they first differ when not.
  let path = goldenPath(name)
  if recording():
    createDir(path.parentDir)
    writeFile(path, rec.text)
    return ""
  if not fileExists(path):
    return "no golden file at " & path
  firstDifference(readFile(path), rec.text)

proc findFirst*(node: MockNode; tag: string; attr = ""; value = ""): MockNode =
  ## The first element under `node`, in document order, with `tag` (and
  ## `attr` = `value` when given); nil when there is none.
  if node.kind != mnkText and node.tag == tag and
      (attr.len == 0 or node.attributes.getOrDefault(attr) == value):
    return node
  for child in node.children:
    let found = findFirst(child, tag, attr, value)
    if found != nil: return found
