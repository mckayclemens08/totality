# Articles from a group

Status, 2026-12-24: built on `claude/group-articles`. **Not yet compiled, run or tried on a phone, and its database tests haven't been run.** The mockup is approved.

An article can go out under a group's name, with "by @username" under it wherever it's shown. The username always shows, because a group can call itself anything. A group's article is always public: friends and close friends belong to a person.

## Why the server keeps a list
Group roles are in end-to-end encrypted rooms, so the server can't read who is an admin. Turning Articles on makes a **page** on the server that says who may publish. The server makes the page's ID at random. The owner's phone then posts it in the group's encrypted room (`GroupPost.articles`), where it counts only from the owner. The Matrix room's ID is never sent.

## Tables (`20261224000001_group_articles.sql`)
| | Holds | Read by | Changed by |
|---|---|---|---|
| `group_pages` | name, owner, who may take it over | its owner | the functions below only |
| `group_page_publishers` | the accounts that may publish besides the owner | the owner, and each person their own row | the functions below only |
| `social_posts.group_page_id` | the page an article went out under | as the article | set when an article is made, by its writer. Never changed afterwards |

Both tables have `owner_id`, `visibility`, RLS on and policies that refuse direct changes. The group's name reaches readers through the article functions, not the tables.

## Who may do what
| | Owner | Admin on the list | Admin not on it | Anyone else |
|---|---|---|---|---|
| Publish, or change their own article | yes | yes | no | no |
| Take any of the group's articles down | yes | yes | no | no |
| Take down or delete their own | yes | yes | yes | yes, if they wrote it |
| See what's published | yes | yes | what's public | what's public |
| Rename, change the list, turn off, hand over | yes | no | no | no |

- `private.group_article_guard` checks the list in the database for every new article and every change to one's text, whatever the app says. It locks the page while it looks, so someone being removed can't slip an article in.
- An account set to private can't publish as a group, or "Anyone can read it" would be false.
- Someone taken off the list can't publish or change anything as the group. What they published stays up until the owner, someone on the list or they themselves take it down.
- **Turning off** takes every article down and deletes the page. Turning on again makes a new page, and nothing comes back by itself. Drafts stay with whoever wrote them.
- **Limits:** one page a group (the phone keeps to that), 20 pages an account and 20 publishers besides the owner. The limits on posts still count against the person.

## Keeping it in step (`GroupsModel+Articles.swift`)
After a load, the phone of whoever owns a page renames it if the group's name changed, and takes off everyone who is no longer an admin. A page that needed nothing is left alone for ten minutes unless its group changes. Each step says how things should be, so repeating one changes nothing.

**Handing the group over.** The page moves in two halves, so somebody always owns it. Once the new owner accepts, the old owner's phone names them on the server (`group_page_offer`). The new owner's phone takes the page (`group_page_accept`) when the new group is theirs. The old owner stays on the list, since they're an admin there. A handover that's called off withdraws the offer.

**Deleting the group** takes the articles down first. If that fails, the deletion stops and says so.

**Deleting an account.** If it's the page's owner, the page goes and other people's articles stay up as their own, without the group's name. If someone was named to take it over, the offer goes with their account.

## A group doc as an article
"Publish as an article…" copies the doc's saved text into the article screen, with synced blocks as text and without attachments. Anyone who can edit the doc can do this. Nothing is kept until they save or publish, and then it's a draft in their own Reader. The doc doesn't change.

## What the server learns
The group's name, its owner, who may publish, who is named to take it over, and the articles. None of it is encrypted, and the Articles page says so. It doesn't learn the room, who the other members are, or anything in chats and docs. Readers see the group's name and the writer's username. Other people can't ask who may publish.

## Known limits
- The list follows the group only when the owner's phone opens Totality. Until then someone who stopped being an admin can still publish. The owner can also switch them off by hand, which counts at once.
- The server believes the page's owner about who is an admin. An altered app could put anyone on its own page's list, but never on another group's.
- Two groups can have the same name, or a well-known one. The username is what tells readers who wrote it.
- The server can't see the handover's steps. An altered app of the person named could take the page before the move is finished.
- Someone who joins later learns the page from the snapshot sent with their invitation. If an old version of the app sent it, their phone says Articles are off until the owner turns them off and on.
- Copies readers saved, and mail already opened, stay after an article is taken down.

## Order to go live
Database, then website, then app. Older apps keep publishing and reading as before: they don't show the group's name, only the writer. The new app on an old server offers no groups. `scripts/rollback-group-articles.sql` undoes the database part and leaves the articles up as their writers' own.
