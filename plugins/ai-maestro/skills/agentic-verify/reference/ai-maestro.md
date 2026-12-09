# With AI Maestro

In AI Maestro the checker can be a separate agent: its own session, its own memory of how this team's work usually fails, and no access to the builder's conversation.

## Hand-off

Send the brief as a message (agent-messaging skill), with the brief itself in the message body:

```bash
amp-send.sh <checker-agent> "Verify: <task>" "$(cat .verify/<task>-brief.md)

Check this task against its criteria. Reply with the verdict format in your instructions."
```

A brief is short text, so the body is enough; attach only large evidence the checker needs.

Put [checker.md](checker.md) in the checker agent's instructions once, so every brief gets the same rules. The checker replies to the same thread with its verdict.

The checker may run on another host: every path in the brief must be something it can reach (a pushed branch, a URL, a shared file), not a folder on your machine.

## Task cards

If the task is on a card (agent-tasks skill), write the verdict on it: `checked by <checker>: PASS` with the evidence, or `FAIL` with the failed criteria. Move the card to review only after a `PASS`. A person approves from there, on the dashboard or the phone.

## Choosing the checker

Any agent that did not work on the task can check it. A team that ships often can keep one agent for this job; it then learns the team's usual failure points. Give it read access to what it must inspect, and no write access to production.
