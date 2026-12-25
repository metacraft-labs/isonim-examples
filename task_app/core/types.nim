## task_app/core/types.nim — plain-value types for the task app.
##
## The `Task` shape lives here, apart from the services and the
## ViewModel, so every module that handles tasks (the services, the
## stand-in, the ViewModel, the leaves) can import it without a cycle.

type
  Task* = object
    ## A single task. Value type — copied freely, no shared identity
    ## beyond `id`. The id is assigned by the store at `saveTask` time
    ## (when the incoming task's id is 0); it is monotonic per store and
    ## stable for the task's lifetime.
    id*: int
    name*: string
    completed*: bool
