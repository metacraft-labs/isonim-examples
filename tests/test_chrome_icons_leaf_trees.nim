## The trees the editor-chrome showcase's web and TUI leaves produce, for a
## set of schemas, compared with the recorded ones
## (`tests/leaf_trees/chrome_icons.txt`).
##
## Each schema (every icon set, one chat and eight, no status dots, another
## active chat) is built on `MockRenderer` with both leaf sets. Every tag,
## attribute, style, text and listener of every tree must be the recorded
## one, so a change to how the leaves are written is shown to leave the
## trees alone. The goldens were recorded from the leaves as they were
## before they were written with the `ui` DSL.

import std/unittest

import isonim/core/owner

import editor_chrome/web/main as chrome_web
import editor_chrome/tui/main as chrome_tui
import ./helpers/tree_dump

proc schemas(): seq[(string, ChromeIconsSchema)] =
  let base = defaultChromeIconsSchema()
  result.add ("default", base)
  for id in ChromeIconsIconSetIds:
    var s = base
    s.iconSet = id
    result.add ("icon set " & id, s)
  var one = base
  one.chatCount = 1
  one.activeIndex = 0
  result.add ("one chat", one)
  var eight = base
  eight.chatCount = 8
  eight.activeIndex = 7
  result.add ("eight chats, last active", eight)
  var quiet = base
  quiet.showStatus = false
  result.add ("no status dots", quiet)
  var first = base
  first.activeIndex = 0
  result.add ("first chat active", first)

proc recordSchemas(): TreeRecord =
  var rec: TreeRecord
  for entry in schemas():
    let name = entry[0]
    let schema = entry[1]
    createRoot proc(disposeRoot: proc()) =
      let r = MockRenderer()
      rec.add "web / " & name,
        chrome_web.buildChromeIconsApp(r, createChromeIconsVM(schema))
      rec.add "tui / " & name,
        chrome_tui.buildChromeIconsTuiApp(r, createChromeIconsVM(schema))
      disposeRoot()
  rec

suite "editor chrome leaf trees":
  test "every schema's trees are the recorded ones":
    let rec = recordSchemas()
    check rec.count == schemas().len * 2
    let difference = compareWithGolden(rec, "chrome_icons")
    if difference.len > 0: checkpoint difference
    check difference.len == 0
