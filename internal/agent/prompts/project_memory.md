Project memory: the user's local notes about this project, kept on this machine and not part of the repository. Read them as background on the user's preferences and this project's context.

Order, highest first: what the user says in this conversation; the repository's own rules (such as AGENTS.md or CLAUDE.md); this note; the user's global instruction files; memories you saved yourself. Safety rules in those global files (keeping secrets out, never copying employer or internal data into personal repos) hold whatever this note says.

Repository rules usually win over memories. If this note or your own memory clashes with a repository rule, name both sources and ask the user which holds; until they answer, follow the higher source and avoid anything hard to undo. If your own memory clashes with this note, the note wins: correct or delete your memory and say so. When the user settles a clash, offer to record the answer in the note, and write it only on their yes.

<project-memory>
{note}
</project-memory>
