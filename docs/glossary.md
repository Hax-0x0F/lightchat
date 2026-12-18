# Glossary

One word for each idea, in docs, code and interface text. Add a term here before you use a new one. When the
list grows, split it into pages under `docs/glossary/` linked from this file, one per area, with the same entries.
`.baseline/check_repo.py` fails when an interface string or a product doc (`docs/`, READMEs) uses a word
that an entry lists under Avoid; a Markdown line that must quote one carries the comment `<!-- glossary: allow -->`.

Each entry is a third-level heading with these lines:

- **Status:** decided (the user chose it), in use (the docs use it consistently), undecided (the user
  chooses; use the English term and report it) or not shown (the interface never names it).
- **Is:** what the term means.
- **Is not:** what it is easily confused with.
- **Avoid:** English words that must not stand for it, comma-separated. They are checked in the docs and
  in the English interface strings.
- **Avoid (pl):** the same for one interface language, named by its code (`pl`, `de`, `pt-BR`). They are
  checked only in that language's interface strings; a rule for `pl` also covers `pl-PL`.
- Optional: the term in each interface language, such as **PL:**.

For example (examples in code blocks are not rules):

```markdown
### Thread

- **Status:** decided
- **PL:** Wątek
- **Is:** a conversation about one matter, with its goal and scope.
- **Is not:** a task in a task tracker.
- **Avoid:** task, ticket
- **Avoid (pl):** zadanie, zgłoszenie
```

## Terms
