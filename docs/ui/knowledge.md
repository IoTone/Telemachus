# Knowledge

The knowledge graph: entities and relations extracted from the team's
documents.

> Entities and relations extracted from the team's documents. Every fact links
> to the document and version that said it; you only see facts from documents
> you can read.

Four figures at the top — **entities**, **relations**, **documents
extracted** and **waiting** — then a search box, a type filter, and
**Extract now**.

## What is in it, and what is not

**Nothing enters without a source.** Every entity and every relation carries
the document *and the version* that said it, and a fact whose only source is a
document you cannot read is not shown to you. An entity that does not exist and
one you cannot see are the same answer, on purpose.

**This is not the [notes graph](notes.md#the-graph).** That one draws links a
person wrote between notes; this one draws what a model read out of documents.
They are deliberately separate screens and are not joined — an authored edge
and an extracted mention are different kinds of statement, and showing them on
one canvas would mean drawing one of them as weaker, which the data already
says better.

## Finding something

**Find an entity** searches by name; **Type** narrows to one kind of entity, or
`any type`. **Details** on an entity shows its relations and its
**mentions** — each one the document, the version, and the passage that said
it.

**The overview.** Before you choose an entity, the tab draws **The
best-connected entities**: the team's graph starting from the entity with the
most relations, each walked out to its whole connected piece before the next is
started, up to 40 entities. An entity with no relation is not drawn there; it is
still in the list. Pressing an entity in the overview opens it.

**A link to an entity.** An open entity has its own address,
`#/knowledge/entity/<id>`, so it can be sent to somebody, and Diana's signed-in
page links the entities her answer names to it.

**Talking through the graph with Diana.** Diana's signed-in page draws the same
picture beside the conversation, around the entity being talked about. A
follow-up that names nobody new stays on that entity; a question that names
another moves to it. Pressing a node asks Diana about it, **Back** returns to the
previous entity and **2 hops** widens the picture, the last two without asking
the model anything.
You can also say or type **"go back"**, **"two hops"**, **"one hop"** or
**"what is … connected to?"** (in Japanese 「戻って」「広げて」「狭めて」
「…とつながっているのは？」); Diana answers those from the graph at once. The **Folder** list offers only the
folders that hold searchable documents you may read, and choosing another one
starts a new conversation.

**The picture.** The entity view also draws the entity's neighbourhood: the
entity in the middle, the entities it has a relation with around it, and a line
for each relation (hover a line for what the relation says). **Hops** widens it
to two steps out. The picture stops at 40 entities, taken in name order, and
says so when it did. Pressing an entity in the picture opens that entity — its
picture, relations and mentions together. **Hide graph**, beside the search, turns both
pictures off and the choice is remembered in this browser; **Show graph** brings it back. It
is the same drawing the Research tab uses for a bookmark, and the
same rule applies: an entity or relation you have no readable mention of is not
drawn.

Entities are deduplicated per team by type and a normalised name, so
`Acme Ltd.` and `Acme Ltd` are one entity. Entities of **different types are
never merged**, even with the same name.

`No entities match. Index documents first, then extract.` is the sequence, and
it is the usual reason the screen looks empty:

1. A document's text has to be extracted — the **Index Documents** workflow.
2. Then the entities can be read out of that text — **Extract now**, or the
   **Index Knowledge** workflow.

A document with text the extractor found nothing in is marked as read so that
it is not offered for ever. `waiting` is how many documents are still to be
extracted.

## Extract now

Queues the extraction as a workflow run — `Extraction queued`. It costs model
requests per document and is bounded per run, so draining a backlog is several
runs rather than one. [Jobs](jobs.md) and [Workflows](workflows.md) show its
progress.

**A new version supersedes.** Re-uploading a document removes the old mentions
and extracts again; deleting a document removes its facts, and any entity left
with no mentions at all goes with them.

## Extraction guidance

**Extraction guidance**, folded at the bottom of the tab, is your team's own
text for the model that builds the graph: which kinds of entity and which
relations matter in your documents. A kendo club might write that schools,
techniques, grades and federations matter, and name predicates such as
`founded_by` and `held_at`. It reads: "They are added after the platform's own
rules, so they steer what the model looks for and cannot change what it
accepts. They apply to documents extracted after you save."

Anyone who can read the graph can read the guidance; changing it needs
`settings:manage`. It is at most 2,000 characters, and every character of it is
spent on every window of every document, so a long text means more, smaller
windows.

## Its limits, stated

- The extractor **drops** any entity or relation whose passage is not a
  verbatim substring of the document's text, and keeps the rest. This is what
  makes a mention checkable rather than plausible.
- A relation whose end the model did not list as an entity is kept when that
  name appears in the text: the end becomes an entity, its mention is the
  document's own text there, and it takes the type the team's graph already
  gives that name (a concept, if the graph has never seen it).
- With no model configured it refuses loudly rather than extracting nothing.
- Relations are not inferred across documents and nothing is scored: this is a
  record of what was said and where, not a confidence model.
