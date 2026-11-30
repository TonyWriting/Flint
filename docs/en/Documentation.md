# Writing documentation

Flint's explanations live in three places: the documentation, code comments, and runtime errors and messages. The documentation explains what Flint is, how to use it and what it promises; code comments explain why the implementation works the way it does; errors and messages tell users what to do at the moment they need it. Each piece of information is maintained in one place, so a change in behavior is updated once, and readers always see the accurate version.

## What to write

The documentation covers what readers need to know in advance and cannot easily get from the code:

- **Actions and choices**: how to configure Flint, start it and continue a session, and what to do in a given situation.
- **External formats**: the plugin manifest, read-only rules, the setup folder layout, and the limits their authors must respect. Plugin and setup authors write against them.
- **Security promises**: which calls run automatically, which need approval, and which paths are protected. Users decide whether to trust Flint on this basis, and reviewers check the code against it.
- **Overall structure**: how the code is layered and how the parts work together. No single file shows this, so [Development](Development.md) explains it.

## What to leave to code and messages

Some content already has a more accurate source, and the documentation leaves it out:

- **Internal algorithms and thresholds**, such as how tokens are estimated or the ratios that trigger trimming: these live in comments next to the code and change with it.
- **What errors and messages explain**, such as why validation failed, what to do when git is missing, or the allowed range of a parameter: users see it the moment it matters.
- **Interaction details visible in the terminal**, such as the layout of approval prompts or the wording of the progress line.
- **Tool instructions written for the model**, such as the preview length or the `json_path` syntax: these live in the tool definitions in `tools/Registry.ps1`.

To decide whether a sentence belongs in the documentation, ask: without it, would readers do something wrong, or be unable to do something? If an error, a message or `/status` tells them when they need it, leave it there.

## How to write

- Lead with the conclusion and what readers need to do, then add the reason in one sentence.
- Describe current behavior; when updating a document, rewrite it to the latest wording instead of keeping earlier versions.
- Explain a new concept in one sentence when it first appears, such as "session", "trajectory" or "read-only rule", then use it directly.
- Develop each concept in one document and link to it from the others; for example, guarded resources are explained in [Plugins](Plugins.md#guarded-resources).
- Give one example, the most typical one, that readers can adapt.

## Languages

Every document has an English and a Chinese version: `README.md` and `docs/en/` are in English, `README_ZH.md` and `docs/zh/` in Chinese. The two versions have the same file names, sections and content, and each links only to documents in its own language. Commands, parameters, field names and code examples stay as they are in both. A change to the documentation updates both versions in the same PR.

## Where it goes

Each document serves one kind of reader: the [README](../../README.md) serves first-time users; [Setup](Setup.md), [Sessions](Sessions.md) and [Tools and permissions](ToolPermissions.md) serve everyday users; [Plugins](Plugins.md) serves plugin authors; and [Development](Development.md) serves people who change Flint's code. Put new content in the document for its reader.

When a code change alters the behavior, formats or promises the documentation describes, update the documentation in the same PR; when only implementation details change, updating the code comments is enough.
