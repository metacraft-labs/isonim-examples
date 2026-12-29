## Web task input tests:
## - Native (`MockRenderer`): Enter in the field adds the task the same way
##   a click on "Add Task" does, while other keys and empty drafts do not.
## - JavaScript (`DomRenderer` via `task_app/web/dom_leaves`): tests the real
##   browser event readers (`eventKey`, `eventIsComposing`, `eventRepeat`)
##   including repeated `keydown` events while a save is still pending and
##   Safari's post-composition Enter (`keyCode == 229`, `isComposing == false`).
##
## MOCK POLICY (JS target): Node has no browser DOM (`std/dom` under
## `-d:nodejs` stubs `createElement` with `style: null`), so the JS suite
## passes a minimal input-element stand-in carrying `value` into the real
## `task_app/web/dom_leaves.makeEnterSubmitHandler` (compiled for JS with the
## real `eventKey`, `eventIsComposing`, `eventRepeat` and `DomRenderer.inputValue`)
## and drives `TaskAppVM` with a stand-in `TaskServices` whose saves settle via
## `FakeAsyncContext` timers so repeated `keydown` events can be dispatched
## while a save is still pending. `dom_leaves`, `leaves_body`, `DomRenderer`,
## `TaskAppVM`, signals and effects are all real.

when defined(js):
  import std/dom

  import nim_everywhere
  import nim_everywhere/async_compat

  import isonim/core/owner
  import isonim/services/deferred
  import task_app/core/vm
  import task_app/web/dom_leaves

  proc makeFakeInput(): DomElement =
    var el: DomElement
    {.emit: [el, " = { value: '' };"].}
    el

  proc makeKeydownEvent(key: cstring; repeat: bool;
                        isComposing: bool; keyCode: int): Event =
    var ev: Event
    {.emit: [ev, " = { type: 'keydown', key: ", key,
             ", repeat: ", repeat, ", isComposing: ", isComposing,
             ", keyCode: ", keyCode, " };"].}
    ev

  type
    DelayedTaskStore = ref object
      saveMs: int
      nextId: int
      tasks: seq[Task]
      savedNames: seq[string]

  proc services(s: DelayedTaskStore): TaskServices =
    TaskServices(
      loadTasks: proc(): PlatformFuture[seq[Task]] =
        let d = newDeferred[seq[Task]]("loadTasks")
        let snap = s.tasks
        discard scheduleAt(1, proc() = d.resolve(snap))
        d.future,
      saveTask: proc(task: Task): PlatformFuture[Task] =
        s.savedNames.add task.name
        let d = newDeferred[Task]("saveTask")
        let incoming = task
        discard scheduleAt(s.saveMs, proc() =
          inc s.nextId
          let saved = Task(id: s.nextId, name: incoming.name,
                           completed: incoming.completed)
          s.tasks.add saved
          d.resolve(saved))
        d.future,
      deleteTask: proc(id: int): PlatformFuture[bool] =
        let d = newDeferred[bool]("deleteTask")
        discard scheduleAt(1, proc() = d.resolve(true))
        d.future,
      clearCompleted: proc(): PlatformFuture[int] =
        let d = newDeferred[int]("clearCompleted")
        discard scheduleAt(1, proc() = d.resolve(0))
        d.future)

  type Scenario = ref object
    name: string
    failures: seq[string]

  proc expect(s: Scenario; ok: bool; what: string) =
    if not ok: s.failures.add what

  proc report(s: Scenario): bool =
    if s.failures.len == 0:
      echo "  [OK] ", s.name
    else:
      echo "  [FAILED] ", s.name
      for f in s.failures: echo "    Check failed: ", f
    s.failures.len == 0

  proc microtaskTurn(): Future[void] =
    newPromise(proc(resolve: proc()) = resolve())

  proc step(ctx: FakeAsyncContext; ms: int) {.async.} =
    for _ in 0 ..< ms:
      ctx.advance(1)
      ctx.runPending()
      drainPlatformCallbacks()
      for _ in 0 ..< 3:
        await microtaskTurn()
      drainPlatformCallbacks()
      ctx.runPending()

  proc taskNames(vm: TaskAppVM): seq[string] =
    for t in vm.visibleTasks: result.add t.name

  proc mountInputHandler(r: DomRenderer; vm: TaskAppVM; input: DomElement):
      tuple[onKeydown: proc(ev: Event); stop: proc()] =
    var stop: proc()
    createRoot proc(d: proc()) =
      stop = d
      createRenderEffect proc() =
        r.setInputValue(input, vm.inputText.val)
    (onKeydown: makeEnterSubmitHandler(r, vm, input), stop: stop)

  proc repeatedKeydownWhileSavePendingGivesOneTask(s: Scenario) {.async.} =
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let store = DelayedTaskStore(saveMs: 20)
    let vm = newTaskAppVM(store.services)
    defer: vm.dispose()
    let r = DomRenderer()
    let input = makeFakeInput()
    let mounted = mountInputHandler(r, vm, input)
    defer: mounted.stop()
    await ctx.step(5)

    r.setInputValue(input, "buy milk")
    # First press starts the save; the input stays populated until save settles.
    mounted.onKeydown(makeKeydownEvent("Enter", repeat = false,
                                       isComposing = false, keyCode = 13))
    s.expect(vm.pendingOps.val == 1,
             "save should be pending after first Enter, got " & $vm.pendingOps.val)
    s.expect(r.inputValue(input) == "buy milk",
             "input should still hold the draft while save is pending")
    # Auto-repeat while the key is held down and the save is still in flight.
    mounted.onKeydown(makeKeydownEvent("Enter", repeat = true,
                                       isComposing = false, keyCode = 13))
    mounted.onKeydown(makeKeydownEvent("Enter", repeat = true,
                                       isComposing = false, keyCode = 13))
    await ctx.step(40)

    s.expect(store.savedNames == @["buy milk"],
             "expected 1 save, got: " & $store.savedNames)
    s.expect(vm.totalCount == 1, "expected 1 task, got " & $vm.totalCount)
    s.expect(vm.taskNames == @["buy milk"],
             "unexpected task names: " & $vm.taskNames)
    s.expect(r.inputValue(input) == "", "input should clear after save")

  proc safariKeyCode229WithIsComposingFalseGivesNone(s: Scenario) {.async.} =
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let store = DelayedTaskStore(saveMs: 20)
    let vm = newTaskAppVM(store.services)
    defer: vm.dispose()
    let r = DomRenderer()
    let input = makeFakeInput()
    let mounted = mountInputHandler(r, vm, input)
    defer: mounted.stop()
    await ctx.step(5)

    r.setInputValue(input, "日本語")
    mounted.onKeydown(makeKeydownEvent("Enter", repeat = false,
                                       isComposing = false, keyCode = 229))
    await ctx.step(40)

    s.expect(store.savedNames.len == 0,
             "keyCode 229 must not submit, got saves: " & $store.savedNames)
    s.expect(vm.totalCount == 0, "expected 0 tasks, got " & $vm.totalCount)
    s.expect(r.inputValue(input) == "日本語",
             "input should remain unchanged after keyCode 229 Enter")

  proc composingEnterGivesNone(s: Scenario) {.async.} =
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let store = DelayedTaskStore(saveMs: 20)
    let vm = newTaskAppVM(store.services)
    defer: vm.dispose()
    let r = DomRenderer()
    let input = makeFakeInput()
    let mounted = mountInputHandler(r, vm, input)
    defer: mounted.stop()
    await ctx.step(5)

    r.setInputValue(input, "日本語")
    mounted.onKeydown(makeKeydownEvent("Enter", repeat = false,
                                       isComposing = true, keyCode = 13))
    await ctx.step(40)

    s.expect(store.savedNames.len == 0,
             "isComposing=true must not submit, got saves: " & $store.savedNames)
    s.expect(vm.totalCount == 0, "expected 0 tasks, got " & $vm.totalCount)
    s.expect(r.inputValue(input) == "日本語",
             "input should remain unchanged while composing")

  proc normalEnterGivesOneTask(s: Scenario) {.async.} =
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let store = DelayedTaskStore(saveMs: 20)
    let vm = newTaskAppVM(store.services)
    defer: vm.dispose()
    let r = DomRenderer()
    let input = makeFakeInput()
    let mounted = mountInputHandler(r, vm, input)
    defer: mounted.stop()
    await ctx.step(5)

    r.setInputValue(input, "write specs")
    mounted.onKeydown(makeKeydownEvent("Enter", repeat = false,
                                       isComposing = false, keyCode = 13))
    await ctx.step(40)

    s.expect(store.savedNames == @["write specs"],
             "expected 1 save, got: " & $store.savedNames)
    s.expect(vm.totalCount == 1, "expected 1 task, got " & $vm.totalCount)
    s.expect(vm.taskNames == @["write specs"],
             "unexpected task names: " & $vm.taskNames)
    s.expect(r.inputValue(input) == "", "input should clear after save")

  {.emit: "process.exitCode = 1;".}

  proc main() {.async.} =
    var ok = true
    proc run(name: string; body: proc(s: Scenario): Future[void]) {.async.} =
      let s = Scenario(name: name)
      await body(s)
      if not s.report(): ok = false
    echo "[Suite] web task input (JS DomRenderer): Enter guards"
    await run("repeated keydown while save is pending gives one task",
      proc(s: Scenario): Future[void] =
        repeatedKeydownWhileSavePendingGivesOneTask(s))
    await run("Enter with keyCode 229 and isComposing false gives none",
      proc(s: Scenario): Future[void] =
        safariKeyCode229WithIsComposingFalseGivesNone(s))
    await run("Enter with isComposing true gives none",
      proc(s: Scenario): Future[void] = composingEnterGivesNone(s))
    await run("normal Enter gives one task",
      proc(s: Scenario): Future[void] = normalEnterGivesOneTask(s))
    if ok:
      {.emit: "process.exitCode = 0;".}

  discard main()
else:
  import std/unittest

  import task_app/main_web
  import ./helpers/async_drive
  import ./helpers/tree_dump

  proc addButton(root: MockNode): MockNode =
    ## The "Add Task" button in the mounted tree.
    result = findFirst(root, "button")
    doAssert result != nil
    doAssert result.textContent == "Add Task"

  proc setInput(r: MockRenderer; input: MockNode; text: string) =
    r.setAttribute(input, "value", text)

  proc pressKey(input: MockNode; key: string) =
    input.fireEventWith("keydown", MockEvent(`type`: "keydown", key: key,
      target: input, currentTarget: input))

  proc inputValue(input: MockNode): string =
    input.attributes.getOrDefault("value")

  proc taskNames(vm: TaskAppVM): seq[string] =
    for t in vm.visibleTasks: result.add t.name

  suite "web task input: Enter submits like Add Task":
    test "Enter adds the typed task":
      let drv = newAsyncDriver()
      defer: drv.shutdown()
      let vm = newTaskAppVM(drv.taskServices)
      let r = MockRenderer()
      let root = buildTaskApp(r, vm)
      drv.flush()
      check vm.totalCount == 0

      let input = leavesFor(vm).inputNode
      check input != nil
      r.setInput(input, "buy milk")
      input.pressKey("Enter")
      drv.flush()

      check vm.totalCount == 1
      check vm.taskNames == @["buy milk"]
      check vm.inputText.val == ""
      check input.inputValue == ""
      check root.addButton.textContent == "Add Task"
      resetWebLeaves()

    test "another key does not add a task":
      let drv = newAsyncDriver()
      defer: drv.shutdown()
      let vm = newTaskAppVM(drv.taskServices)
      let r = MockRenderer()
      discard buildTaskApp(r, vm)
      drv.flush()

      let input = leavesFor(vm).inputNode
      r.setInput(input, "buy milk")
      input.pressKey("a")
      drv.flush()

      check vm.totalCount == 0
      check input.inputValue == "buy milk"
      resetWebLeaves()

    test "Enter on an empty field adds nothing, as the button does":
      let drv = newAsyncDriver()
      defer: drv.shutdown()
      let vm = newTaskAppVM(drv.taskServices)
      let r = MockRenderer()
      let root = buildTaskApp(r, vm)
      drv.flush()

      let input = leavesFor(vm).inputNode
      r.setInput(input, "")
      input.pressKey("Enter")
      drv.flush()
      check vm.totalCount == 0
      check input.inputValue == ""

      r.setInput(input, "")
      root.addButton.fireEvent("click")
      drv.flush()
      check vm.totalCount == 0
      check input.inputValue == ""
      resetWebLeaves()

    test "Enter then a click give two tasks for two texts":
      let drv = newAsyncDriver()
      defer: drv.shutdown()
      let vm = newTaskAppVM(drv.taskServices)
      let r = MockRenderer()
      let root = buildTaskApp(r, vm)
      drv.flush()

      let input = leavesFor(vm).inputNode
      r.setInput(input, "buy milk")
      input.pressKey("Enter")
      drv.flush()
      check vm.totalCount == 1
      check vm.taskNames == @["buy milk"]
      check input.inputValue == ""

      r.setInput(input, "write specs")
      root.addButton.fireEvent("click")
      drv.flush()
      check vm.totalCount == 2
      check vm.taskNames == @["buy milk", "write specs"]
      check input.inputValue == ""
      resetWebLeaves()

    test "a click on Add Task still adds the typed task":
      let drv = newAsyncDriver()
      defer: drv.shutdown()
      let vm = newTaskAppVM(drv.taskServices)
      let r = MockRenderer()
      let root = buildTaskApp(r, vm)
      drv.flush()

      let input = leavesFor(vm).inputNode
      r.setInput(input, "buy milk")
      root.addButton.fireEvent("click")
      drv.flush()

      check vm.totalCount == 1
      check vm.taskNames == @["buy milk"]
      check vm.inputText.val == ""
      check input.inputValue == ""
      resetWebLeaves()
