# Notess

A native macOS note-taking app centred on a dated journal of plain Markdown files, with an LLM agent that distils those notes into a linked "second brain".

## Language

### Notes

**Vault**:
The single user-chosen folder that holds all notes as plain Markdown files; the app's entire world.
_Avoid_: Workspace, library, notebook

**Journal**:
The dated part of the Vault, holding all Daily Entries organised by year and month.
_Avoid_: Diary, timeline, calendar

**Daily Entry**:
The one note per calendar day, in which everything written that day lives.
_Avoid_: Daily note, journal file, day file

**Free Note**:
A note the user creates in any folder of the Vault outside the Journal; it is not tied to a single day.
_Avoid_: Page, document

**Section**:
The span of a note from one second-level heading to the next heading of level 1 or 2; the unit that fulltext search matches and Brain Notes cite (search shows each matching note once, at its first matching Section). The text before the first second-level heading is one more, introductory Section.
_Avoid_: Block, chunk, topic, chapter

**Task**:
An action, either open or completed, written within and belonging to a specific note. Its context comes from that note, its headings and any enclosing Tasks, without a separate project assignment.
_Avoid_: To-do, action item, Agent operation

**Open Task**:
A Task that has not been completed, regardless of whether it has a Due Date or when that date falls.
_Avoid_: Active Task, in-progress Task

**Due Date**:
The optional calendar day by which a Task should be completed; an Open Task becomes overdue on the following local calendar day. It is not a start date or a reminder.
_Avoid_: Start date, scheduled date, reminder

**Task Overview**:
The read-only combined view of Tasks in saved Daily Entries and Free Notes, excluding Brain Notes.
_Avoid_: Task manager, project board

**Tag**:
A `#word` token (hash immediately followed by a word containing at least one letter) outside code, compared case-insensitively and Unicode-normalised. In the Tag Timeline it marks its nearest preceding heading, including all descendants until the next heading of equal or higher rank; text before any heading stays local, while fulltext search still filters by the Section containing the Tag.
_Avoid_: Label, category, topic

**Tag Timeline**:
For one Tag, the complete tagged heading subtrees in saved Daily Entries, grouped by date newest first and in note order within a day, without repeating descendants already included by a tagged ancestor. It is read-only and includes neither unsaved edits nor Free Notes or Brain Notes. Clicking a Tag in a note or in a Tag Timeline Section opens its Tag Timeline, like selecting the Tag in the Tags sidebar.
_Avoid_: Tag view, Tag feed, Tag page

**Tag Group**:
A flat, named collection of Tags in the Tags sidebar that only organises them: a Tag may belong to several Tag Groups and stays in All Tags, and grouping never changes notes, files or what a Tag means. Tag Groups are kept per Vault on this Mac, outside the Vault and the search index.
_Avoid_: Tag folder, parent Tag, category

**Ungrouped Tags** (UI label "Nezařazené"):
The Tags of saved Daily Entries that belong to no Tag Group, in the order of All Tags. The Tags sidebar shows them between the Tag Groups and All Tags once at least one Tag Group exists; All Tags is unchanged.
_Avoid_: Unsorted Tags, orphan Tags

**Wiki-link**:
A `[[Note]]` reference to another note by its file name, optionally to one of its headings with `[[Note#Heading]]`, or a `[[#Heading]]` reference to a heading in the note containing the link. The note is found by file name anywhere in the Vault, ignoring case; duplicate names resolve by the rule documented on `WikiLinkResolver`.
_Avoid_: Internal link, backlink (a backlink is a wiki-link seen from its target)

**Note Link**:
A reference usable outside Notess that opens a particular note, optionally at a heading of any level, in its Vault on the same Mac. It refers to the same destination after note moves or renames and heading renames; it neither publishes the note nor grants access to it. It names its destination only by the identities of the Vault and the note, never by title or path.
_Avoid_: Section Link, shared link, Wiki-link

**Local Path Link**:
A reference in a note to a file or folder on this Mac by its absolute path or a path beginning with `~/`, inside or outside the Vault. It names whatever occupies that path, not a particular item that can be followed after a move or rename.
_Avoid_: Note Link, Wiki-link, attachment

**Note Identity**:
The durable id a Note Link destination carries in its own Markdown (the `notess-id` front matter key, ADR 0006). It is added only when a link is first copied and survives moves and renames as long as the metadata is preserved.
_Avoid_: Note ID in a registry, path id

**Vault Identity**:
The durable id stored in the Vault's hidden `.notess-vault.json` file, which tells a Note Link's Vault apart from other Vaults wherever the folder lives.
_Avoid_: Vault path, Vault name

**Heading Identity**:
The durable identity of a particular H1-H6 heading, retained when that heading moves or is renamed. Two same-title headings are distinct destinations. A heading destination is not a Section.
_Avoid_: Heading title id, heading ordinal, Section Identity

**Known Vault Location**:
A folder where this Mac last saw a Vault, with the Vault Identity read there, kept in local preferences. Note Links use it to find their Vault; when the Vault is no longer there, the user locates its new folder and Notess checks its identity before remembering it.
_Avoid_: Vault registry, recent Vaults

**Image Gallery**:
The ordered collection of all image occurrences in one note's current text, including unsaved edits, independent of heading boundaries, folded content or what the editor shows. Each insertion is its own occurrence, even of a repeated image; image-like text in code is none. The enlarged preview opens it at the clicked occurrence and browses it without wrapping. Unlike a Section, it is not bounded by headings. The Tag Timeline is an intentional exception: its gallery contains only the displayed tagged Section, but breadcrumbs retain the enclosing headings from the saved source note.
_Avoid_: Album, slideshow, H1 gallery

### Second brain

**Brain Note**:
A note whose content is written and maintained solely by the Agent, capturing facts about one Entity distilled from the user's notes.
Notess may save Note Link identity metadata after confirmation; this does not make the content user-editable.
_Avoid_: Wiki page, summary, knowledge note

**Citation**:
The link from a fact in a Brain Note back to the Section it was derived from; a fact without a Citation does not exist.
_Avoid_: Source, reference, backlink

**Entity**:
A real-world thing the second brain tracks (by default a person, company, project or place); each Entity has exactly one Brain Note.
_Avoid_: Object, item, subject

**Brain Run**:
One execution of the Agent over the Vault, processing every note changed since the last successful Brain Run.
_Avoid_: Sync, job, processing

**Brain Conversation**:
A continuing, read-only exchange between the user and the Agent that answers questions, starting from Brain Notes and consulting saved original notes or other sources when needed. The Agent never writes to the Vault in a Brain Conversation: the operating system enforces this for the whole Copilot CLI process tree, while shell, web and writes outside the Vault stay unrestricted, and there are no approvals or grants. It is distinct from a Brain Run, does not count as processing changed notes and does not advance the last successful Brain Run. Answer evidence links do not redefine a Citation. Its history is stored outside the Vault, per Vault, and can be reopened and continued after a restart.
_Avoid_: Brain Run, CLI job, search, chat

**Agent operation**:
One Brain Run or one turn of a Brain Conversation. At most one Agent operation is active per Vault; it keeps that Vault until it and the Copilot CLI processes it owns have stopped.
_Avoid_: Job, task, session

**Agent**:
The LLM process that reads the user's notes. In a Brain Run it creates or updates Brain Notes; in a Brain Conversation it only investigates and answers.
_Avoid_: Bot, assistant, AI
