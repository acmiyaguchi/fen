// Model of fen's provider network path for one session, as it works today.
//
//   agent.step-loop  -> llm-start
//   shared/streaming -> retry.with-retry over attempts; each attempt gets a
//                       fresh SSE parser/state, but deltas go straight to the
//                       event bus as they arrive (no buffering per attempt)
//   retry            -> transient failure (429/5xx/transient curl code/2xx
//                       stream without terminal event) and attempts left:
//                       emit :provider-retry, back off (cancellable), retry
//   finalize-stream  -> assistant message built from the LAST attempt only
//   agent            -> llm-end, append message, then
//                       ok:    assistant-stream-end {:final? true}
//                       error: :error   (no stream-end)
//   cancel           -> CANCEL-MARKER at a yield (stream tick or backoff):
//                       aborted assistant appended, :cancelled (no llm-end,
//                       no stream-end)
//
// The TUI side is `ingest`, a pure (tui, event) -> tui step that mirrors
// extensions/adapters/presenters/tui/ingest.fnl. FIXES names the candidate
// fixes that are enabled, by issue number:
//   "629"  :provider-retry drops the open row's superseded text
//   "630"  :error and :cancelled close the open streaming row
//
// The code carries both fixes (#629, #630), so current == fixed; unfixed
// preserves the unfixed behaviour for negative conformance.
//
// Input assumption (see FINDINGS): one text block per provider attempt, and
// hosted-tool items come before it (a hosted item ends the current block in
// the Responses reducer, so text after it would open a second content index,
// which this model does not represent).
module network {
  const FIXES: Set[str]

  pure val MAX_TURNS = 2
  pure val REPLY_LEN = 2
  pure val MAX_ATTEMPTS = 2

  // A streamed token remembers which turn and attempt produced it (ghost data).
  type Tok = { turn: int, attempt: int, idx: int }

  type Event =
    | User
    | LlmStart
    | TextDelta(Tok)
    | HostedStart
    | HostedEnd
    | ProviderRetry
    | LlmEnd
    | StreamEnd
    | Error
    | Cancelled

  type Row = { kind: str, toks: List[Tok], streaming: bool }

  // tui.state slice: transcript rows, the open streaming row
  // (streaming-assistant-rows, one content index), hosted tools, retry flag.
  type Tui = { rows: List[Row], open: int, hosted: bool, retrying: bool }

  type Msg = { turn: int, outcome: str, toks: List[Tok] }

  pure def closeOpen(t: Tui): Tui =
    if (t.open < 0) t
    else { ...t,
           rows: t.rows.replaceAt(t.open, { ...t.rows[t.open], streaming: false }),
           open: -1 }

  pure def pushRow(t: Tui, kind: str): Tui =
    { ...t, rows: t.rows.append({ kind: kind, toks: [], streaming: false }) }

  pure def ingest(t: Tui, e: Event): Tui = match e {
    | User => t.pushRow("user")
    | LlmStart => { ...t, retrying: false }
    | TextDelta(tok) =>
        if (t.open < 0)
          { ...t,
            rows: t.rows.append({ kind: "assistant", toks: [tok], streaming: true }),
            open: t.rows.length() }
        else
          { ...t,
            rows: t.rows.replaceAt(t.open,
                    { ...t.rows[t.open], toks: t.rows[t.open].toks.append(tok) }) }
    | HostedStart => { ...t, hosted: true }
    | HostedEnd => { ...t, hosted: false }.pushRow("info") // hosted-tool-row
    | ProviderRetry =>
        // today: clear hosted tools (#574) and show retrying; streamed text kept
        val base = { ...t, hosted: false, retrying: true }
        if (FIXES.contains("629") and base.open >= 0)
          { ...base,
            rows: base.rows.replaceAt(base.open, { ...base.rows[base.open], toks: [] }) }
        else base
    | LlmEnd => { ...t, hosted: false, retrying: false }
    | StreamEnd => { ...closeOpen(t), hosted: false, retrying: false }
    | Error =>
        val base = { ...t, hosted: false, retrying: false }
        (if (FIXES.contains("630")) closeOpen(base) else base).pushRow("error")
    | Cancelled =>
        val base = { ...t, hosted: false, retrying: false }
        (if (FIXES.contains("630")) closeOpen(base) else base).pushRow("cancelled")
  }

  pure def emitAll(t: Tui, evs: List[Event]): Tui =
    evs.foldl(t, (acc, e) => ingest(acc, e))

  // The TUI after each of evs in turn (conformance compares every one).
  pure def trail(t: Tui, evs: List[Event]): List[Tui] =
    evs.foldl([], (acc, e) =>
      acc.append(ingest(if (acc.length() == 0) t else acc[acc.length() - 1], e)))

  // ---- state ----
  var phase: str          // "idle" | "streaming" | "backoff"
  var turn: int
  var attempt: int
  var buf: List[Tok]      // latest attempt's stream state (latest.state)
  var hostedOpen: bool
  var visible: bool       // complete-once stream-state.visible?
  var history: List[Msg]  // agent.messages (assistant side)
  var finalAttempt: int -> int
  var tui: Tui
  var lastAction: str
  var emitted: List[Event] // ghost: every bus event, for trace replay
  var views: List[Tui]     // ghost: the TUI after each emitted event

  action init = all {
    phase' = "idle", turn' = 0, attempt' = 0, buf' = [], hostedOpen' = false,
    visible' = false, history' = [], finalAttempt' = Map(),
    tui' = { rows: [], open: -1, hosted: false, retrying: false },
    lastAction' = "init", emitted' = [], views' = [],
  }

  action startTurn = all {
    phase == "idle", turn < MAX_TURNS,
    phase' = "streaming", turn' = turn + 1, attempt' = 1, buf' = [],
    hostedOpen' = false, visible' = false,
    history' = history, finalAttempt' = finalAttempt,
    tui' = tui.emitAll([User, LlmStart]), emitted' = emitted.concat([User, LlmStart]),
    views' = views.concat(tui.trail([User, LlmStart])),
    lastAction' = "startTurn",
  }

  action streamToken = all {
    phase == "streaming", buf.length() < REPLY_LEN, not(hostedOpen),
    val tok = { turn: turn, attempt: attempt, idx: buf.length() }
    all {
      buf' = buf.append(tok), visible' = true,
      tui' = tui.ingest(TextDelta(tok)), emitted' = emitted.append(TextDelta(tok)),
      views' = views.append(tui.ingest(TextDelta(tok))),
      phase' = phase, turn' = turn, attempt' = attempt, hostedOpen' = hostedOpen,
      history' = history, finalAttempt' = finalAttempt,
      lastAction' = "streamToken",
    }
  }

  action hosted(start: bool): bool = all {
    phase == "streaming", hostedOpen != start, buf.length() == 0,
    hostedOpen' = start,
    tui' = tui.ingest(if (start) HostedStart else HostedEnd), emitted' = emitted.append(if (start) HostedStart else HostedEnd),
    views' = views.append(tui.ingest(if (start) HostedStart else HostedEnd)),
    phase' = phase, turn' = turn, attempt' = attempt, buf' = buf,
    visible' = visible, history' = history, finalAttempt' = finalAttempt,
    lastAction' = if (start) "hostedStart" else "hostedEnd",
  }

  // One HTTP attempt finishes. "transient" covers 429, 5xx, transient curl
  // codes, and a 2xx stream that ended without its terminal event.
  action attemptEnd(outcome: str): bool = all {
    phase == "streaming",
    outcome != "complete" or buf.length() == REPLY_LEN,
    turn' = turn, hostedOpen' = false, visible' = visible,
    lastAction' = outcome,
    if (outcome == "transient" and attempt < MAX_ATTEMPTS)
      all {
        phase' = "backoff", attempt' = attempt, buf' = buf,
        history' = history, finalAttempt' = finalAttempt,
        tui' = tui.ingest(ProviderRetry), emitted' = emitted.append(ProviderRetry),
        views' = views.append(tui.ingest(ProviderRetry)),
      }
    else if (outcome == "complete")
      all {
        phase' = "idle", attempt' = attempt, buf' = buf,
        history' = history.append({ turn: turn, outcome: "ok", toks: buf }),
        finalAttempt' = finalAttempt.put(turn, attempt),
        tui' = tui.emitAll([LlmEnd, StreamEnd]), emitted' = emitted.concat([LlmEnd, StreamEnd]),
        views' = views.concat(tui.trail([LlmEnd, StreamEnd])),
      }
    else
      all {
        phase' = "idle", attempt' = attempt, buf' = buf,
        history' = history.append({ turn: turn, outcome: "error", toks: [] }),
        finalAttempt' = finalAttempt.put(turn, attempt),
        tui' = tui.emitAll([LlmEnd, Error]), emitted' = emitted.concat([LlmEnd, Error]),
        views' = views.concat(tui.trail([LlmEnd, Error])),
      }
  }

  action backoffDone = all {
    phase == "backoff",
    phase' = "streaming", attempt' = attempt + 1, buf' = [], hostedOpen' = false,
    turn' = turn, visible' = visible, history' = history,
    finalAttempt' = finalAttempt, tui' = tui, emitted' = emitted, views' = views,
    lastAction' = "backoffDone",
  }

  // Ctrl-C / deadline / finalize lands at the next cooperative yield.
  action cancel = all {
    phase == "streaming" or phase == "backoff",
    phase' = "idle", turn' = turn, attempt' = attempt, buf' = buf,
    hostedOpen' = false, visible' = visible,
    history' = history.append({ turn: turn, outcome: "aborted", toks: [] }),
    finalAttempt' = finalAttempt.put(turn, attempt),
    tui' = tui.ingest(Cancelled), emitted' = emitted.append(Cancelled),
    views' = views.append(tui.ingest(Cancelled)),
    lastAction' = "cancel",
  }

  action step = any {
    startTurn,
    streamToken,
    hosted(true),
    hosted(false),
    nondet o = Set("complete", "transient", "permanent").oneOf()
    attemptEnd(o),
    backoffDone,
    cancel,
  }

  // Conformance only (conform.sh): the same steps without cancel. Cancel is
  // enabled in every busy state, so plain `step` traces rarely complete a
  // turn; these traces replay completions and retried completions too.
  action stepNoCancel = any {
    startTurn,
    streamToken,
    hosted(true),
    hosted(false),
    nondet o = Set("complete", "transient", "permanent").oneOf()
    attemptEnd(o),
    backoffDone,
  }

  // ---- properties ----
  pure def assistantRows(t: Tui): List[Row] =
    t.rows.select(r => r.kind == "assistant")

  // Once a turn is over, nothing is still streaming into the transcript.
  val noOpenRowWhenIdle = phase == "idle" implies tui.open < 0

  // Text from an attempt that retry threw away is never on screen.
  val noSupersededText =
    phase == "idle" implies
      tui.assistantRows().foldl(true, (ok, r) =>
        ok and r.toks.foldl(true, (ok2, k) =>
          ok2 and (finalAttempt.keys().contains(k.turn)
                   implies k.attempt == finalAttempt.get(k.turn))))

  // An assistant row never mixes text from two turns.
  val rowsSingleTurn =
    tui.assistantRows().foldl(true, (ok, r) =>
      ok and r.toks.foldl(true, (ok2, k) => ok2 and k.turn == r.toks[0].turn))

  // Every successful reply is shown exactly as it was persisted.
  val okReplyDisplayed =
    history.foldl(true, (ok, m) =>
      ok and (m.outcome == "ok" implies
        tui.assistantRows().foldl(false, (found, r) => found or r.toks == m.toks)))

  // #574 regression: no hosted tool outlives its turn.
  val noHostedWhenIdle = phase == "idle" implies not(tui.hosted)

  val boundedAttempts = attempt <= MAX_ATTEMPTS

  val allInvariants = and {
    noOpenRowWhenIdle, noSupersededText, rowsSingleTurn, okReplyDisplayed,
    noHostedWhenIdle, boundedAttempts,
  }
}

module current { import network(FIXES = Set("629", "630")).* }
module fixed { import network(FIXES = Set("629", "630")).* }
module unfixed { import network(FIXES = Set()).* }
module fix629 { import network(FIXES = Set("629")).* }
module fix630 { import network(FIXES = Set("630")).* }
