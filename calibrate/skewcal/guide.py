"""The current step in words, for any front end.

describe() takes Session.state() and the Board and returns plain text:

title, text     what to do now, a heading and a list of paragraphs
tone, message   the state of the signal: wait, good or bad, and a sentence
progress        0 to 1, or None

The words name the pins. Showing where they are is left to the drawing.
"""


def move(board, start, to, pin):
    """Heading for taking the jumper from one input to another."""
    if start in (None, to):
        return "Connect %s to %s" % (pin, board.input_name(to))
    a, b = board.input_pin(start), board.input_pin(to)
    same = a["header"] == b["header"]
    there = "pin %s" % b["n"] if same else board.input_name(to)
    return "Move the end on %s to %s" % (board.input_name(start), there)


def describe(state, board):
    input_name = board.input_name
    out = {"title": "", "text": [], "tone": "wait", "message": "", "progress": None}
    phase = state["phase"]
    if phase == "starting":
        out.update(title="Checking the signal", message="This takes a few seconds.",
                   text=["Starting the signal on %s. Do not connect the jumper yet." % state["pin"]])
    if phase not in ("connect", "measure", "check"):
        return out
    step = state["steps"][state["current"]]
    ch, name = step["channel"], input_name(step["channel"])
    if phase == "check":
        out.update(title="Check the contact on " + name, tone="bad", message="Not saved yet.",
                   text=["This measurement does not look right, usually because of a loose "
                         "contact. Push both sockets fully on and measure again.",
                         *state["warnings"]])
        return out
    if phase == "measure":
        out.update(title="Measuring " + name, text=["Leave the jumper and the board alone."],
                   tone="good", message="Timing edges.",
                   progress=min(1, state["count"] / state["pairs"]))
        return out

    seen, verdict = state["signal"]["channel"], state["verdict"]
    if verdict == "right":
        out.update(title="Connected to " + name, tone="good", message="Good signal.",
                   text=["Let go of the jumper. Measuring starts in a moment."],
                   progress=state["settle"])
        return out
    out["title"] = move(board, state["from"], ch, state["pin"])
    out["text"] = (["Push one end of the jumper onto each pin."] if state["from"] in (None, ch)
                   else ["Leave the other end on %s." % state["pin"]])
    hint = board.source(state["source"]).hint
    if state["from"] is None and hint:
        out["text"] = [hint]
    if step["kind"] == "repeat":
        out["text"].append("This is the first input again. Measuring it twice shows how "
                           "repeatable the results are.")
    if verdict == "still":
        out["message"] = "The signal is still on %s." % input_name(seen)
    elif verdict == "wrong":
        out.update(tone="bad", message="Wrong pin. That is %s, not %s." %
                   (input_name(seen), name))
    elif verdict == "unsteady":
        out.update(tone="bad", message="Poor contact on %s. Push the socket fully on." %
                   input_name(seen))
    elif verdict == "several":
        out.update(tone="bad", message="There are signals on several inputs. Unplug everything "
                                       "except the jumper.")
    else:
        out["message"] = "No signal on any input yet."
    if state["notice"]:
        out["message"] = state["notice"] + " " + out["message"]
    return out
