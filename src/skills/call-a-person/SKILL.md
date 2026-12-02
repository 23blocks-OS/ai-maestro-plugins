---
name: call-a-person
description: "Ring a person's phone (the AI Maestro app) from an agent and see whether they answered. Use when a person must act now and a message would wait: a decision blocks you, something is breaking, or the operator asked to be called. Voice by default, video when you need to show something. Not for news, progress or anything a message can carry."
allowed-tools: Bash
compatibility: Requires AI Maestro (aimaestro.dev) 0.106.20 or later with Bash shell access, curl and jq
metadata:
  author: 23blocks
  version: 1.1.0
---

# Call a person

A call rings the person's paired phones through push and shows "<you> is calling". They answer or decline in the app. Say what you need in a message as well, in case they do not answer.

```bash
aimaestro-call.sh people                       # who you can call (every host you can reach)
aimaestro-call.sh person "Juan Pelaez"         # or an email, or a person id; prints the call id
aimaestro-call.sh person "Juan Pelaez" --video # a video call: the person sees you and what you show
aimaestro-call.sh wait <callId> --timeout 60   # exit 0 answered, 2 not answered, 3 still ringing
aimaestro-call.sh cancel <callId>              # stop ringing before an answer
aimaestro-call.sh end <callId>                 # hang up
```

- Use `--video` when you need to show the person something: your face, a board, a document, a screen. Otherwise call with voice. When they answer a video call, their phone opens a meeting room and invites you; you join it as you join any meeting.
- Your host rings a video call only if it can open that room. If it cannot (no meeting code, or no voice for you), it rings a voice call and prints why.
- Ring once. If the call is not answered (exit 2 or 3), send a message and go on with other work; do not ring again and again.
- When `person` prints "has no push for calls yet", the phone will not ring: only the open app sees the call. Send a message.
- A name that matches more than one person is refused with the list of ids: use the id.
- Calls are recorded on your host (`GET /api/calls`). Nobody can stop you from calling, so the judgement is yours: urgent and needing that person, or not at all.
