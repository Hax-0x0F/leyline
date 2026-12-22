---
name: write-docs
description: Use when writing or reworking prose for people in the repo: a README, ADR, finding, roadmap or page in docs/. Covers the reader's question, answer first, the humanizer or asd-ste100 pass and a fresh-reader test. Not for AGENTS.md rules or text sent as the user.
---

# Writing docs people can read

The linter in `.baseline/docs_lint.py` already checks length, filler words, dashes, semicolons and broken links. This skill
covers what a linter cannot see: whether the text answers the reader's question, and how fast.

## 1. Name the reader and the question

Before you write, finish this sentence for yourself: "This is for <who>, who comes here to <do or decide what>."
Name a role and a situation, such as "someone who clones the repo for the first time and wants a working build".
"Developers" is not a reader. If you cannot finish the sentence, ask the user or write a shorter document.

The sentence is for you. Put it in the file only when the file has no other place that says who it is for.

## 2. Answer first

The first paragraph answers the question from step 1: what this is, and where to start. Background, history and
alternatives come after it, or go in an ADR and get a link. A reader who stops after the first paragraph should
still know what to do next.

In a component README the first screen holds what the component does, one command that runs it, and its limits.

## 3. One need per file

Each file serves one of these needs, after Diátaxis:

| Need | Form | Home in this repo |
|---|---|---|
| Do a task | numbered steps that work when followed in order | the component README, a skill |
| Look something up | lists and tables that match the structure of the code | the component README, the glossary |
| Understand why | prose with the reasons and the options that lost | an ADR, a finding |

When a file starts to serve two needs, split it and link the parts. Do not repeat a fact that has a home. Link it.

## 4. Write for someone who was not there

- Give each rule or decision its reason in the same sentence or the next one. A reader who knows the reason can
  handle the case the rule did not foresee.
- Write reasoning as paragraphs. A list drops the "because" and the "unless" between items, so keep lists for
  parallel items: steps, options, fields.
- Add one example that runs: a command with its output, a config snippet, a request and its reply. Take it
  from a real run, not from memory.
- Skip what the code says plainly, such as argument lists and file trees. Write what the code cannot say: why it
  is this way, what was tried, where it breaks.
- Use the glossary terms. A new term goes into the glossary first.
- Put the most important item first in every list and section.

## 5. Pass the draft through a style skill

Pick the skill by the need from step 3:

- Do a task: the `asd-ste100` skill, Strict mode for the steps and STE-flavored for the text around them. The
  reader follows the steps and cannot ask what a sentence meant.
- Look something up: `asd-ste100`, STE-flavored.
- Understand why: the `humanizer` skill in embedded mode. Strict STE would flatten the reasons into a manual.

Keep the strength of every claim in both skills. "May have failed" stays "may have failed". A rewrite adds no
cause, frequency or mechanism that the draft did not state.

Then run `scripts/check.sh` or `python3 -I .baseline/docs_lint.py FILE` and fix what it reports.

## 6. Test with a fresh reader

Do this for a new README, a new ADR, and any page that people other than its author will use to act.

1. Write 3 to 5 questions the reader from step 1 would ask, in their words. Add one question the document
   does not answer.
2. Start a subagent with no repo context. Give it only the document and the questions, and tell it to answer
   from the document alone, to quote the passage it used, and to say "not in the document" when it cannot answer.
3. Read the answers:
   - A wrong answer means the text is ambiguous. Rewrite the passage it quoted.
   - "Not in the document" for a question the text meant to answer means the answer is missing or buried. Move it
     up or make it explicit.
   - A made-up answer to the extra question means the text implies more than it says. Narrow it.
   - An answer that needed many quotes means the answer is spread out. Gather it in one place.
4. Fix the text and repeat the failed questions once. Report the questions and the result to the user with
   the change.

When you cannot start a subagent, do the same reading yourself in a new pass, and say so in your report.
