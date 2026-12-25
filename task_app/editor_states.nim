## task_app/editor_states.nim — the task app's editor states.
##
## This is the editor's whole setup for the task app's stories: for each
## state, the stand-in's parameters, the network profile it is shown under,
## and the filter and draft the screen opens with. The editor constructs the
## ViewModel over `newTaskStandIn(params).withNetwork(profile)` and renders
## the View (or, for a component story, the one component); no state sets
## ViewModel signals or renders a layout of its own. Every control works in
## every state, because the stand-in implements every operation over its
## own store.

import isonim/services/network

import ./core/[standin, network_services, vm]

export standin, network_services, vm

type
  TaskViewPart* {.pure.} = enum
    ## What a story shows: the whole screen, or one of its components.
    app, input, filterBar, list, summary

  TaskEditorState* = object
    group*: string         ## The story's group in the editor.
    name*: string          ## The story's name in the editor.
    description*: string
    params*: TaskStandInParams
    profile*: NetworkProfile
    filter*: FilterMode    ## The filter the screen opens with.
    draft*: string         ## The text in the input when the screen opens.
    part*: TaskViewPart
    expected*: TaskListState  ## Where the first load ends, for tests.

const
  TaskPagesGroup* = "Task App / Pages"
  TaskInputGroup* = "Task App / TaskInput"
  TaskFilterBarGroup* = "Task App / FilterBar"
  TaskListGroup* = "Task App / TaskList"
  TaskSummaryBarGroup* = "Task App / SummaryBar"
  TaskStoryGroups* = [TaskPagesGroup, TaskInputGroup, TaskFilterBarGroup,
                      TaskListGroup, TaskSummaryBarGroup]

proc completedInbox(): seq[TaskFixture] =
  for t in InboxTasks: result.add (name: t.name, completed: true)

proc largeInbox(n: int): seq[TaskFixture] =
  for i in 1 .. n:
    result.add (name: "Task " & $i, completed: i mod 3 == 0)

const
  TwoActive: seq[TaskFixture] = @[
    (name: "Pick up groceries", completed: false),
    (name: "Reply to design feedback", completed: false)]
  MixedCompletion: seq[TaskFixture] = @[
    (name: "Pick up groceries", completed: false),
    (name: "Reply to design feedback", completed: true)]

proc state(group, name, description: string; part: TaskViewPart;
           tasks: seq[TaskFixture] = InboxTasks; filter = fmAll; draft = "";
           failing: set[TaskServiceOp] = {};
           profile = InstantNetwork): TaskEditorState =
  TaskEditorState(group: group, name: name, description: description,
    params: taskStandInParams(tasks, failing), profile: profile,
    filter: filter, draft: draft, part: part,
    expected: (if TaskServiceOp.load in failing: TaskListState.failed
               else: TaskListState.ready))

proc taskEditorStates*(): seq[TaskEditorState] =
  ## Every task story the editor lists, in catalog order.
  let p = TaskViewPart.app
  @[
    state(TaskPagesGroup, "Inbox",
      "All tasks (filter=All) with three active rows", p),
    state(TaskPagesGroup, "Today",
      "Active filter over the same inbox", p, filter = fmActive),
    state(TaskPagesGroup, "Completed",
      "Completed filter with every task done", p, tasks = completedInbox(),
      filter = fmCompleted),
    state(TaskPagesGroup, "Empty (4G)",
      "No tasks yet, over a 4G connection", p, tasks = @[],
      profile = FourGNetwork),
    state(TaskPagesGroup, "Large (4G)",
      "500 tasks, a third of them done, over a 4G connection", p,
      tasks = largeInbox(500), profile = FourGNetwork),
    state(TaskPagesGroup, "Inbox (slow 3G)",
      "The inbox loading over a slow mobile connection", p,
      profile = Slow3GNetwork),
    state(TaskPagesGroup, "Load fails (4G)",
      "The task list fails to load", p, failing = {TaskServiceOp.load},
      profile = FourGNetwork),
    state(TaskPagesGroup, "Save fails (4G)",
      "The inbox loads; adding, toggling or removing a task fails", p,
      failing = {TaskServiceOp.save, TaskServiceOp.delete,
                 TaskServiceOp.clear},
      profile = FourGNetwork),

    state(TaskInputGroup, "Empty", "Placeholder visible, no draft text",
      TaskViewPart.input, tasks = @[]),
    state(TaskInputGroup, "With Draft",
      "Draft text 'buy milk' awaiting submit", TaskViewPart.input,
      tasks = @[], draft = "buy milk"),

    state(TaskFilterBarGroup, "All Selected",
      "Default selection — every task visible", TaskViewPart.filterBar),
    state(TaskFilterBarGroup, "Active Selected",
      "Only uncompleted tasks visible", TaskViewPart.filterBar,
      filter = fmActive),
    state(TaskFilterBarGroup, "Completed Selected",
      "Only completed tasks visible", TaskViewPart.filterBar,
      tasks = @[(name: InboxTasks[0].name, completed: true),
                InboxTasks[1], InboxTasks[2]],
      filter = fmCompleted),

    state(TaskListGroup, "Empty", "No tasks; empty-state copy",
      TaskViewPart.list, tasks = @[]),
    state(TaskListGroup, "Two Active", "Two unchecked tasks in insertion order",
      TaskViewPart.list, tasks = TwoActive),
    state(TaskListGroup, "Mixed Completion", "One active, one completed",
      TaskViewPart.list, tasks = MixedCompletion),

    state(TaskSummaryBarGroup, "Active Only",
      "1 item left; no clear-completed visible", TaskViewPart.summary,
      tasks = @[(name: "One thing left", completed: false)]),
    state(TaskSummaryBarGroup, "With Completed",
      "1 item left; clear button enabled", TaskViewPart.summary,
      tasks = MixedCompletion),
  ]

proc findTaskEditorState*(group, name: string;
                          state: var TaskEditorState): bool =
  for s in taskEditorStates():
    if s.group == group and s.name == name:
      state = s
      return true

proc findTaskEditorState*(storyId: string; state: var TaskEditorState): bool =
  ## By the editor's story id, `group & " / " & name`.
  for s in taskEditorStates():
    if s.group & " / " & s.name == storyId:
      state = s
      return true

proc newTaskVMFor*(state: TaskEditorState; seed: int64 = 1): TaskAppVM =
  ## The ViewModel of `state`: over the stand-in with the state's
  ## parameters, behind the state's network profile, opening on the
  ## state's filter and draft.
  newTaskAppVM(newTaskStandIn(state.params).withNetwork(state.profile, seed),
    state.filter, state.draft)
