# Findings

What we learned about an area that the code alone does not show. One file per area, such as
`audio.md`, at most 300 lines. Code links a finding by its anchor: `docs/findings/audio.md#decoder-delay`.

Each finding is a second-level heading with a claim, then its evidence and confidence:

```markdown
## Decoder delay

The decoder emits 529 samples of silence before the first decoded sample.

- Evidence: `tools/audio/probe.py` on `tests/fixtures/tone.mp3`, commit abc1234.
- Confidence: confirmed (2026-12-03)
```

Confidence is confirmed, likely or unknown. Edit a finding when it changes and delete it when it stops
being true. A finding that only one line of code needs becomes a comment at that line.
