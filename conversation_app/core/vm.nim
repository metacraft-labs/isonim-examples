## conversation_app/core/vm.nim — the conversation app's ViewModel.
##
## The ViewModel holds the screen's state and reaches the outside world only
## through the `ConversationServices` it is given (see `services.nim` for
## which implementation runs where). It never sleeps, never builds fixture
## data and never knows whether a network is simulated.
##
## Every answer it waits for is an async value (`isonim/services/async_value`):
## the first screen, the rest of the list, the selected conversation's
## transcript and the reply to the last prompt. Each takes its question from
## what the user's actions write (that a load was started, which
## conversation was chosen, which prompt was sent) and calls one service
## operation for it. When a question is replaced (another conversation is
## chosen, Retry is pressed, the reply is stopped), the async value drops the
## old answer and cancels its call, so the ViewModel keeps no counter to tell
## a current answer from a stale one. Everything the View reads (`phase`,
## `transcript`, `replyPhase`, ...) is derived from those values, so no
## action writes a phase or a loading flag by hand.
##
## How it keeps the screen useful while data is on its way:
##
## - *Placeholders.* Until the first response, `phase` is `loading` and the
##   View draws skeleton rows (`placeholderRows`); while a transcript loads it
##   draws skeleton bubbles; after a prompt is sent and before the first
##   increment of the reply, `replyPhase` is `waiting` and the View shows a
##   typing indicator.
## - *Batching.* The first screen comes from one call, `loadInitialScreen`,
##   which returns the first page of the list and the first conversation's
##   transcript together: one round trip before both can show, not two. The
##   transcript that came with it is shown at once (a known answer), not
##   fetched again.
## - *Initial screen first, then backfill.* Only `pageSize` conversations
##   are requested up front; the rest of the list is fetched afterwards in
##   pages of `backfillPageSize`, as one stream of pages, while the user can
##   already read and type.
## - *Streaming.* The reply to a prompt is a stream; `replyText` grows with
##   each increment and the View shows it as it grows. `cancelReply` stops it.
## - *The prompt shown at once.* A sent prompt joins the transcript in the
##   frame it is sent, before the service has recorded it, as a guess over
##   the transcript (`isonim/services/optimistic`), not as a write into it.
##   When the reply is complete, the prompt and the reply join the
##   transcript together and the guess ends in the same frame. When the
##   reply fails, the guess is taken back in the frame that shows the error
##   and the prompt's text returns to the draft if the draft is empty. When
##   the reply is stopped, or the user moves elsewhere, the service may
##   already have recorded the prompt: the guess stays until a transcript
##   read again holds it, or until it times out.
## - *Readiness marks.* `readiness` records, per load, when the conversation
##   list and the transcript first show real data and when they are
##   complete; `replyReadiness` does the same for each reply. Tests, the
##   editor and measurement tools read them.
##
## The View reads the state with `val`, which subscribes the reading effect
## to it; outside a reactive scope (an action, a test, a tool) `val` reads
## without subscribing.

import std/[options, sequtils, strutils, tables]

import isonim/viewmodel
import isonim/core/[signals, computation, batch]
import isonim/services/[readiness, async_value, optimistic]

import ./services

export services, readiness, viewmodel, signals, computation

type
  LoadPhase* {.pure.} = enum
    loading, ready, failed

  ReplyPhase* {.pure.} = enum
    idle      ## No reply in progress.
    waiting   ## Prompt sent, no increment yet.
    streaming ## Increments arriving.
    failed    ## The reply broke off; `replyError` says why.

  Prompt = object
    ## A question to the assistant. `at`, the prompt's place in the
    ## transcript, is what makes the same text sent again a new question:
    ## the transcript grows with every prompt sent.
    conversationId: string
    text: string
    at: int

  Backfill = object
    ## Where the rest of the list starts, after the first screen.
    offset, total: int

  Created = object
    ## A conversation the user created, with how many pages of the list
    ## had arrived then: a page that arrives after it counts it in its
    ## total.
    summary: ConversationSummary
    arrivalsBefore: int

  ConversationVM* = ref object of ViewModel
    services: ConversationServices
    pageSize*: int
    backfillPageSize*: int
    backfillConcurrency*: int        ## Backfill pages asked for at a time.
    arrivals: int                    ## Backfill pages arrived, ever.
    arrivalOf: Table[int, int]
      ## For each page of the current backfill, by offset: its number among
      ## `arrivals`. Pages are shown in list order, which need not be the
      ## order they arrived in, and only arrival says what a total counts.
    readiness*: ReadinessMarks       ## Elements "conversations" and "transcript".
    replyReadiness*: ReadinessMarks  ## Element "reply", one load per prompt.

    # What the user's actions write; the questions are derived from them.
    started: Signal[bool]            ## A load was started.
    chosen: Signal[string]           ## The conversation picked; "" for the first.
    created: Signal[seq[Created]]    ## Newest first, since the last load.
    createError: Signal[string]
    prompt: Signal[Option[Prompt]]   ## The prompt whose reply is wanted.
    draft*: Signal[string]
    knownTranscript: Option[(string, seq[Message])]
      ## A transcript that came with the first screen, until it is shown.

    # The answers.
    screen: AsyncValue[InitialScreen]
    backfill: AsyncValue[seq[ConversationPage]]
    messages: AsyncValue[seq[Message]]
    shown: Overlay[seq[Message]]
      ## `messages` with the sent prompts it does not hold yet.
    sent: Guess[seq[Message]]
      ## The guess for the prompt whose reply is wanted; nil when none.
    reply: AsyncValue[string]        ## The reply's text so far.

    # What the View reads.
    phase*: Memo[LoadPhase]
    loadError*: Memo[string]
    conversations*: Memo[seq[ConversationSummary]]
    totalConversations*: Memo[int]
    backfilling*: Memo[bool]
    selectedId*: Memo[string]
    transcriptLoading*: Memo[bool]
    transcript*: Memo[seq[Message]]
    transcriptError*: Memo[string]
    replyPhase*: Memo[ReplyPhase]
    replyText*: Memo[string]
    replyError*: Memo[string]
    placeholderRows*: Memo[int]   ## Skeleton rows the list shows now.
    remaining*: Memo[int]         ## Conversations not yet in the list.
    canSend*: Memo[bool]

const
  DefaultPageSize* = 20
  DefaultBackfillPageSize* = 50
  DefaultBackfillConcurrency* = 6
    ## Six: the connections a browser opens to one host over HTTP/1.1
    ## (https://developer.mozilla.org/en-US/docs/Web/HTTP/Guides/Connection_management_in_HTTP_1.x),
    ## so asking for more at once only queues them in the browser.

# ---------------------------------------------------------------------------
# Internals
# ---------------------------------------------------------------------------

proc pagesFrom(vm: ConversationVM; start: Backfill):
    ServiceStream[ConversationPage] =
  ## The rest of the list as one stream of pages, in list order. The first
  ## screen says how long the list is, and the service answers each page by
  ## its offset alone, so pages are asked for in rounds of up to
  ## `backfillConcurrency` at once rather than each after the last has
  ## arrived; the next round starts when every page of the last one has
  ## been shown. Pages are emitted in order, each as soon as it and every
  ## page before it have arrived. A
  ## later total that is larger (the list grew) is read on to; an empty page
  ## ends the list; when the last page asked for is short, reading goes on
  ## from where it ended. Cancelling the stream (a new load) stops the
  ## paging: pages still in flight are dropped (the service cannot stop
  ## them). A page that fails fails the stream.
  newServiceStream[ConversationPage](proc(e: StreamEmitter[ConversationPage]) =
    let size = vm.backfillPageSize
    let window = max(1, vm.backfillConcurrency)
    if size < 1:
      e.fail("backfill page size must be at least 1, not " & $size)
      return
    vm.arrivalOf.clear()
    var latest = start.total       # the largest total any page has said
    var nextAsk = start.offset     # the next offset to ask for
    var asked: seq[int]            # the offsets asked for, in order
    var arrived = initTable[int, ConversationPage]()  # by index in `asked`
    var emitted = 0                # pages emitted, in order
    var ended = false
    proc stopped(): bool = ended or not e.isActive
    var fill: proc()
    proc ask(i: int) =
      # One page; a helper, so that each callback keeps its own index.
      vm.services.loadConversations(asked[i], size).onComplete(
        proc(page: ConversationPage) =
          if stopped(): return
          inc vm.arrivals
          vm.arrivalOf[page.offset] = vm.arrivals
          arrived[i] = page
          latest = max(latest, page.total)
          var p: ConversationPage
          # `pop` moves the page out; a `let` of the lookup could be a view
          # into the table that deleting the entry destroys.
          while emitted < asked.len and arrived.pop(emitted, p):
            inc emitted
            e.emit(p)
            if not e.isActive: return
            if p.items.len == 0:
              ended = true
              e.finish()
              return
            if emitted == asked.len and p.items.len < size:
              nextAsk = asked[^1] + p.items.len
          fill(),
        proc(message: string) =
          if stopped(): return
          ended = true
          e.fail(message))
    fill = proc() =
      # A round asks once every page asked so far has been shown.
      if stopped() or emitted < asked.len: return
      while asked.len - emitted < window and nextAsk < latest:
        asked.add nextAsk
        nextAsk += size
        ask(asked.len - 1)
      if emitted == asked.len:
        ended = true
        e.finish()
    fill())

proc message(p: Prompt): Message =
  ## The prompt as the transcript shows it before the service has answered.
  ## Its id is negative, so it is never taken for a message the service
  ## numbered.
  Message(id: -(p.at + 1), role: Role.user, text: p.text)

proc holds(msgs: seq[Message]; p: Prompt): bool =
  ## The transcript records `p`: its own message, written when the reply
  ## completed, or the service's copy of it, a user message with its text at
  ## or after its place (the service numbers its messages itself).
  let mine = p.message
  for i, m in msgs:
    if m.role == Role.user and
        (m.id == mine.id or (i >= p.at and m.text == p.text)):
      return true

proc withdrawPrompt(vm: ConversationVM): bool =
  ## The reply to the sent prompt is no longer wanted. The service may
  ## already have recorded the prompt, so it stays shown until a transcript
  ## read holds it, or until its guess times out. True when a prompt was
  ## waiting for its reply (`sent` is cleared whenever its reply settles).
  if vm.sent == nil: return false
  vm.sent.succeeded()
  vm.sent = nil
  true

# ---------------------------------------------------------------------------
# Actions
# ---------------------------------------------------------------------------

proc load*(vm: ConversationVM) =
  ## Load the first screen (one batched call), then backfill the list.
  ## Calling it again (Retry) asks for the first screen again; an answer to
  ## an earlier load is never shown.
  vm.readiness.beginLoad()
  batch proc() =
    discard vm.withdrawPrompt()
    vm.prompt.val = none(Prompt)
    vm.chosen.val = ""
    vm.created.val = @[]
    vm.createError.val = ""
    if not vm.started.value: vm.started.val = true
    else: vm.screen.refresh(pending = true)

proc select*(vm: ConversationVM; conversationId: string) =
  ## Show another conversation. A reply still streaming is cancelled.
  if untrack(proc(): bool =
      conversationId == vm.selectedId.val and not vm.transcriptLoading.val):
    return
  batch proc() =
    discard vm.withdrawPrompt()
    vm.prompt.val = none(Prompt)
    vm.chosen.val = conversationId

proc setDraft*(vm: ConversationVM; text: string) =
  vm.draft.val = text

proc send*(vm: ConversationVM) =
  ## Send the draft as a prompt and stream the reply into `replyText`. The
  ## prompt is shown in the transcript at once, as a guess; the reply joins
  ## it when complete.
  if not untrack(proc(): bool = vm.canSend.val): return
  let p = Prompt(conversationId: untrack(proc(): string = vm.selectedId.val),
                 text: vm.draft.value.strip,
                 at: untrack(proc(): seq[Message] = vm.transcript.val).len)
  vm.replyReadiness.beginLoad()
  batch proc() =
    vm.draft.val = ""
    vm.sent = vm.shown.guess(
      proc(msgs: seq[Message]): seq[Message] =
        result = msgs
        result.insert(p.message, min(p.at, msgs.len)),
      confirm = proc(msgs: seq[Message]): bool = msgs.holds(p))
    vm.prompt.val = some(p)

proc cancelReply*(vm: ConversationVM) =
  ## Stop the reply being streamed; what arrived so far is discarded, as the
  ## service does not record a cancelled reply. The prompt stays shown, and
  ## the transcript is read again, quietly, to learn whether the service
  ## recorded it.
  batch proc() =
    vm.prompt.val = none(Prompt)
    if vm.withdrawPrompt(): vm.messages.refresh()

proc dismissReplyError*(vm: ConversationVM) =
  vm.prompt.val = none(Prompt)

proc newConversation*(vm: ConversationVM; title = "") =
  ## Create a conversation and show it at the top of the list.
  proc created(summary: ConversationSummary) =
    # Its transcript is known to be empty: shown without a fetch.
    vm.knownTranscript = some((summary.id, newSeq[Message]()))
    let entry = Created(summary: summary, arrivalsBefore: vm.arrivals)
    batch proc() =
      discard vm.withdrawPrompt()
      vm.prompt.val = none(Prompt)
      vm.created.val = @[entry] & vm.created.value
      vm.createError.val = ""
      vm.chosen.val = summary.id

  proc failed(message: string) =
    vm.createError.val = message

  # Owned: an answer that arrives after the ViewModel is disposed writes
  # nothing.
  vm.own(vm.services.createConversation(title), created, failed)

# ---------------------------------------------------------------------------
# Construction
# ---------------------------------------------------------------------------

proc newConversationVM*(services: ConversationServices;
                        pageSize = DefaultPageSize;
                        backfillPageSize = DefaultBackfillPageSize;
                        autoLoad = true;
                        backfillConcurrency = DefaultBackfillConcurrency):
    ConversationVM =
  ## A ViewModel over `services`. With `autoLoad` it starts loading the
  ## first screen at once. Raises `ValueError` for a page size, backfill
  ## page size or backfill concurrency below 1.
  for (name, value) in [("pageSize", pageSize),
                        ("backfillPageSize", backfillPageSize),
                        ("backfillConcurrency", backfillConcurrency)]:
    if value < 1:
      raise newException(ValueError, name & " must be at least 1, not " & $value)
  result = withViewModel proc(dispose: proc()): ConversationVM =
    let vm = ConversationVM(
      services: services,
      pageSize: pageSize,
      backfillPageSize: backfillPageSize,
      backfillConcurrency: backfillConcurrency,
      readiness: newReadinessMarks("conversation:"),
      replyReadiness: newReadinessMarks("conversation:"),
      started: createSignal(false),
      chosen: createSignal(""),
      created: createSignal[seq[Created]](@[]),
      createError: createSignal(""),
      prompt: createSignal(none(Prompt)),
      draft: createSignal(""),
      disposeProc: dispose)

    # The first screen: the list's first page and the first transcript.
    vm.screen = createAsync(
      proc(): Option[int] =
        if vm.started.val: some(vm.pageSize) else: none(int),
      proc(size: Option[int]): PlatformFuture[InitialScreen] =
        services.loadInitialScreen(size.get),
      onDone = proc(size: Option[int]; s: InitialScreen) =
        let items = s.conversations.items
        if items.len > 0 and vm.chosen.value.len == 0:
          # The first conversation is about to be shown with this transcript.
          vm.knownTranscript = some((items[0].id, s.transcript))
        vm.readiness.markFirst("conversations")
        vm.readiness.markComplete("transcript"))
    vm.phase = createMemo(proc(): LoadPhase =
      # A conversation created meanwhile is a screen the user can use.
      if vm.screen.ready or vm.created.val.len > 0: LoadPhase.ready
      elif vm.screen.status == AsyncStatus.failed: LoadPhase.failed
      else: LoadPhase.loading)
    vm.loadError = createMemo(proc(): string =
      if vm.createError.val.len > 0: vm.createError.val
      else: vm.screen.error)

    # The rest of the list, once the first screen is there. A new load makes
    # the question `none` (the old paging is cancelled) and then a new one.
    vm.backfill = createAsyncStream(
      proc(): Option[Backfill] =
        if not vm.screen.ready: return none(Backfill)
        let page = vm.screen.val.conversations
        some(Backfill(offset: page.items.len, total: page.total)),
      proc(b: Option[Backfill]): ServiceStream[ConversationPage] =
        vm.pagesFrom(b.get),
      marks = vm.readiness, element = "conversations")
    # Paging is running until the stream of pages settles.
    vm.backfilling = createMemo(proc(): bool = vm.backfill.inFlight)

    vm.selectedId = createMemo(proc(): string =
      if vm.chosen.val.len > 0: return vm.chosen.val
      if not vm.screen.ready: return ""
      let items = vm.screen.val.conversations.items
      if items.len > 0: items[0].id else: "")

    # The selected conversation's transcript.
    let transcriptOf = proc(): Option[string] =
      let id = vm.selectedId.val
      if vm.phase.val != LoadPhase.loading and id.len > 0: some(id)
      else: none(string)
    vm.messages = createAsync(
      transcriptOf,
      proc(id: Option[string]): PlatformFuture[seq[Message]] =
        services.loadTranscript(id.get),
      known = proc(id: Option[string]): Option[seq[Message]] =
        # Shown once: reopening the conversation later reads it again.
        if vm.knownTranscript.isSome and vm.knownTranscript.get[0] == id.get:
          result = some(vm.knownTranscript.get[1])
          vm.knownTranscript.reset(),
      # Another conversation's transcript is never shown while this one
      # loads: each conversation is a first load, so the View draws its
      # skeleton from `loading` alone.
      keepPrevious = false)
    # The transcript with the prompts the service has not answered yet, each
    # shown only over its own conversation's transcript.
    vm.shown = createOverlay(vm.messages, transcriptOf)
    vm.transcriptLoading = createMemo(proc(): bool = vm.messages.loading)
    vm.transcript = createMemo(proc(): seq[Message] =
      # Only the selected conversation's own messages: a failed load keeps
      # nothing older on screen.
      if vm.messages.ready: vm.shown.val else: @[])
    vm.transcriptError = createMemo(proc(): string = vm.messages.error)

    # The reply to the last prompt, its increments folded into its text.
    # When it is complete, the prompt and the reply join the transcript and
    # the reply ends, in the same frame; when it fails, the prompt leaves the
    # transcript in the frame of the error.
    vm.reply = createAsyncStream(
      proc(): Option[Prompt] = vm.prompt.val,
      proc(p: Option[Prompt]): ServiceStream[string] =
        services.sendPrompt(p.get.conversationId, p.get.text),
      init = proc(p: Option[Prompt]): string = "",
      fold = proc(text: var string; increment: string) = text.add(increment),
      marks = vm.replyReadiness, element = "reply",
      onSettled = proc(p: Option[Prompt]; outcome: Outcome[string]) =
        let g = vm.sent
        vm.sent = nil
        if outcome.kind == OutcomeKind.answered:
          # One local fact, which the guess's predicate then finds: the
          # guess ends in this frame, so no frame shows the prompt twice.
          var msgs = vm.messages.value
          msgs.add p.get.message
          msgs.add Message(id: -(p.get.at + 2), role: Role.assistant,
                           text: outcome.value)
          # A read still in flight (the one a stop started) may answer with
          # what the service held before this reply, and its answer would
          # replace the local write: ask again instead, quietly.
          let reading = untrack(proc(): bool = vm.messages.inFlight)
          vm.messages.mutate(msgs)
          if reading: vm.messages.refresh()
          vm.prompt.val = none(Prompt)
        elif vm.draft.value.len == 0:
          # The user loses nothing: the prompt goes back to the draft.
          vm.draft.val = p.get.text
        if g != nil: g.settle(outcome))
    vm.replyPhase = createMemo(proc(): ReplyPhase =
      case vm.reply.status
      of AsyncStatus.idle: ReplyPhase.idle
      of AsyncStatus.loading, AsyncStatus.pending: ReplyPhase.waiting
      of AsyncStatus.ready:
        (if vm.reply.done: ReplyPhase.idle else: ReplyPhase.streaming)
      of AsyncStatus.failed: ReplyPhase.failed)
    vm.replyText = createMemo(proc(): string =
      # The reply to the prompt sent last; an earlier reply's text is not
      # shown while the next one is awaited.
      if vm.reply.status in {AsyncStatus.ready, AsyncStatus.failed}:
        vm.reply.val
      else: "")
    vm.replyError = createMemo(proc(): string = vm.reply.error)

    vm.conversations = createMemo(proc(): seq[ConversationSummary] =
      var rows: seq[ConversationSummary]
      proc add(c: ConversationSummary) =
        # Each row once: a conversation created meanwhile shifts the
        # service's offsets by one, so a page can repeat a row.
        for r in rows:
          if r.id == c.id: return
        rows.add c
      for c in vm.created.val: add c.summary
      if vm.phase.val != LoadPhase.loading:
        for c in vm.screen.val.conversations.items: add c
        for page in vm.backfill.val:
          for c in page.items: add c
      # The selected row follows its transcript, as the next read would.
      if vm.messages.ready:
        let id = vm.selectedId.val
        let msgs = vm.shown.val
        for r in rows.mitems:
          if r.id == id:
            r.messageCount = msgs.len
            r.preview = (if msgs.len > 0: previewOf(msgs[^1].text) else: "")
      rows)
    vm.totalConversations = createMemo(proc(): int =
      let pages = vm.backfill.val
      let rows = vm.conversations.val.len
      if pages.len > 0 and pages[^1].items.len == 0:
        # The service had nothing more: the list is complete.
        return rows
      # The total of the page that arrived last: pages are shown in list
      # order, which need not be the order they arrived in.
      var total = vm.screen.val.conversations.total
      var lastArrival = 0
      for p in pages:
        let n = vm.arrivalOf.getOrDefault(p.offset)
        if n > lastArrival:
          lastArrival = n
          total = p.total
      let first = vm.screen.val.conversations.items
      for c in vm.created.val:
        # Counted by no total yet: no page arrived after it, and the first
        # screen was answered before it existed.
        if c.arrivalsBefore >= lastArrival and
            not first.anyIt(it.id == c.summary.id):
          inc total
      max(total, rows))
    vm.placeholderRows = createMemo(proc(): int =
      if vm.phase.val == LoadPhase.loading: min(vm.pageSize, 6) else: 0)
    vm.remaining = createMemo(proc(): int =
      max(0, vm.totalConversations.val - vm.conversations.val.len))
    vm.canSend = createMemo(proc(): bool =
      vm.phase.val == LoadPhase.ready and vm.selectedId.val.len > 0 and
        not vm.transcriptLoading.val and vm.draft.val.strip.len > 0 and
        vm.replyPhase.val in {ReplyPhase.idle, ReplyPhase.failed})
    vm
  if autoLoad: result.load()
