# Sessions

Each time Flint starts, it begins a **session**. A session has an ID and holds the full conversation from the first question: your questions, the model's answers and the result of every tool call. The model service does not keep the conversation, so Flint sends it with every model request. On exit, Flint shows the token usage and the `-Resume` command to continue the session.

## Stopping and continuing

While Flint works, the progress line shows `Working (12s · s to stop · Ctrl+C to exit)`. Pressing `s` stops only the **current turn**; the session stays and Flint returns to the input prompt. Reads and model requests stop at once. A write in progress (a file write, a program call outside its read-only rules, or an Azure request that makes a change) finishes first, so the outcome of every change is known. Calls in the same batch that have not started do not run.

`Ctrl+C` stops at once and quits: Flint ends all subprocesses, saves the session and shows the `-Resume` command. A write in progress may or may not have taken effect, and its result is recorded as unconfirmed.

After a stop, the conversation stays complete: Flint notes for the model that the turn was stopped, and which results are confirmed and which are not. You can then type a new instruction to change direction, or type `/c` to have the model first check the actual state of unconfirmed steps and then finish the original task. A session resumed with `-Resume` can also continue with `/c`.

When a model reply reaches the `-MaxOutputTokens` limit, it is cut off and Flint reports the answer as incomplete; type `/c` and the model continues from where it stopped.

## Context budget

Flint sends the whole conversation with every request, so the longer the conversation, the larger the request. Request and answer share the deployment's context window, `context_window` in `flint.ini`; what remains after reserving `-MaxOutputTokens` for the answer is the request's **input budget**.

As the conversation nears the budget, Flint replaces large tool results the model has already read with placeholders, starting with the earliest, and the terminal shows a `Context trimmed` line. The model can get the original back when it needs it: Azure and program results saved in `.flint/results/` can be read again exactly, and regular files can be read again, though their content may have changed. Replacement affects only what is sent to the model; the trajectory keeps the full results.

If the request is still near the limit after replacement, Flint shows `Context is nearly full`; finish the current task, then start a new session. A request over the budget ends the turn with an error. `/status` shows the current usage and the input budget.

## Parallel tool calls

The model can propose several tool calls in one reply. Consecutive read-only calls run in parallel, up to `-MaxParallelTools` per group; writes and other calls that need approval run in order and wait for earlier reads to finish. For example, in "read A, read B, change A, read A again", the first two reads run in parallel, the change waits for them, and the last read waits for the change. Which calls count as read-only is decided by the [permission rules](ToolPermissions.md). A tool that fails or times out does not affect the results of the other tools in its group.

## Trajectories

Flint records each session as a **trajectory**, saved by default in `.flint/trajectories/` in the working directory: one file per session, one event per line, append-only. The trajectory records the conversation, tool calls, approvals, retries, token usage and the time each step took, plus the Git commit Flint runs from, so a trajectory can be matched to a code version. Credentials are redacted before writing, and the API key is never written. If the trajectory cannot be written, Flint stops before any further action.

`-TrajectoryDirectory` changes where trajectories are saved; Azure and program result files stay in `.flint/results/` in the working directory. When the working directory is a Git repository, add `.flint/` to its `.gitignore`.

`-Resume` lists the sessions saved in the working directory, most recently active first, and resumes the one you choose; the `-Resume <session-id>` command shown at exit resumes its session directly. Resuming restores the conversation and usage from the trajectory and must run in the original working directory. A resumed session uses the currently installed plugins and starts without earlier approvals.

## Command-line parameters

| Parameter | Default | Description |
|---|---|---|
| `-MaxTurns` | `30` | Maximum model turns per input. |
| `-MaxToolCalls` | `80` | Maximum tool calls per input. |
| `-MaxParallelTools` | `4` | Read-only tools per parallel group; 1 runs every call in order. |
| `-RequestTimeoutSec` | `300` | Time limit for one model request, in seconds, including retries. |
| `-ToolTimeoutSec` | `30` | Time limit for one tool call, in seconds, including retries but not the wait for approval. |
| `-MaxOutputTokens` | `16384` | Maximum tokens per model reply, including reasoning tokens. It is reserved from the context window and must be less than `context_window`. |
| `-TrajectoryDirectory` | `.flint/trajectories/` | Where trajectories are saved; by default under the working directory. |
| `-NoAzure` | Off | Skip Azure sign-in and use only the file tools and programs from plugins. |

The `-Resume` command shown on exit includes the parameters that differ from their defaults.
