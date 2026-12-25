# Articles from a group

Status, 2026-12-24: built on `claude/group-articles`. **Not yet compiled, run or tried on a phone, and its database tests haven't been run.** The mockup is approved.

An article can go out under a group's name, with "by @username" under it wherever it's shown. The username always shows, because a group can call itself anything. A group's article is always public: friends and close friends belong to a person.

## Why the server keeps a list
Group roles are in end-to-end encrypted rooms, so the server can't read who is an admin. Turning Articles on makes a **page** on the server that says who may publish. The server makes the page's ID at random. The owner's phone then posts it in the group's encrypted room (`GroupPost.articles`). The Matrix room's ID is never sent.

## Whose page it is
A page's ID isn't a secret, and any group's owner can post one in their own room. So a page is bound to its group:
- The owner's phone makes a random 32-byte key with the page. The key is only in the group's encrypted room (`GroupPageRef`).
- The server keeps a **binding**: HMAC-SHA256 of the room's ID under that key. Only the page's owner can set it. Without the key it can't be matched to a room.
- A phone works the binding out for the group that names the page. If it doesn't fit, Articles are off there, and the page is never offered, accepted, renamed, listed, taken down or published to from that group (`GroupsModel.place`).
- In the room, only the owner's word counts: their `.articles` post, or the page in a snapshot they sent. An admin's snapshot never sets it, even when the owner has said nothing.

**After a handover** the page still fits the room before until it's taken over. A phone finds that room from the handover it checked, or, if it has nothing kept, from what the new room says it follows. Anyone can write that in a room they make, so it counts only for the group's owner, whose own account made the room. While a phone can't tell, for example because the room hasn't fully arrived, nothing is turned on, changed, published or deleted, and it says so.

A page owned by someone other than the group's owner is never taken as a sign that it should move.

## Tables (`20261224000001_group_articles.sql`)
| | Holds | Read by | Changed by |
|---|---|---|---|
| `group_pages` | name, owner, binding, and after a handover who may take it over with their room's binding | its owner | the functions below only |
| `group_page_publishers` | the accounts that may publish besides the owner | the owner, and each person their own row | the functions below only |
| `social_posts.group_page_id` | the page an article went out under | as the article | set when an article is made, by its writer. Never changed afterwards |

Both tables have `owner_id`, `visibility`, RLS on and policies that refuse direct changes. The group's name reaches readers through the article functions, not the tables.

## Who may do what
| | Owner | Admin on the list | Admin not on it | Anyone else |
|---|---|---|---|---|
| Publish, or change their own article | yes | yes | no | no |
| Take any of the group's articles down | yes | yes | no | no |
| Take down or delete their own | yes | yes | yes | yes, if they wrote it |
| See what's published | what they could read anyway, and that there are others | the same | what they could read anyway | what they could read anyway |
| Rename, change the list, turn off, hand over | yes | no | no | no |

- `private.group_article_guard` checks the list in the database for every new article and every change to one's text, whatever the app says. It locks the page while it looks, so someone being removed can't slip an article in.
- The list of what's published follows each writer's own privacy and blocks. Someone who may take articles down also gets the ID of each one they can't read, shown as "An article you can't see", with no title, username or date.
- An edit that changes the text or the cover needs the list too. No app sends the group with an edit, so older apps' edits work as before.
- An account set to private can't publish as a group, or "Anyone can read it" would be false.
- Someone taken off the list can't publish or change anything as the group. What they published stays up until the owner, someone on the list or they themselves take it down.
- **Turning off** takes every article down and deletes the page. Turning on again makes a new page, and nothing comes back by itself. Drafts stay with whoever wrote them.
- **Limits:** one page a group (the phone keeps to that), 20 pages an account, made or taken over, and 20 publishers besides the owner. The limits on posts still count against the person.

## Keeping it in step (`GroupsModel+Articles.swift`)
After a load, the phone of whoever owns a page renames it if the group's name changed, and takes off everyone who is no longer an admin. A page that needed nothing is left alone for ten minutes unless its group changes. Each step says how things should be, so repeating one changes nothing.

**People who join later.** They can't read what was posted before they were invited, and an invitation from an admin or an older app doesn't tell them the page. Each `.articles` post says who it's new to. When someone has joined who isn't in any of them, the owner's phone posts the same page again. Nothing is posted when everyone has heard, and the page itself doesn't change.

**Handing the group over.** Whoever is offered a page can take it at once, so nothing is offered until the handover is finished and can't be called off. Then:
1. The old owner's phone reads the old room afresh. It has to say the handover finished, with this new owner and this new room, and the page has to be bound to the old room.
2. It offers the page to the new owner with the new room's binding (`group_page_offer`). This is kept as one of the handover's remaining steps, so it's tried until it's done, also if the old owner leaves the new group.
3. The new owner's phone takes it (`group_page_accept`) only if the binding offered fits their room. It sends the binding it checked, and the server refuses if the offer has changed since. The page then has that binding.

The page always has an owner. Until the new one has it, their Articles page says who it's waiting for. The old owner stays on the list, since they're an admin there. While a handover is under way the page's settings can't be changed.

**Deleting the group** closes its page first (`group_page_close`). In one step, under one lock, the server checks that the caller may take articles down and that the page is for this group, takes everything down, and says yes only if nothing is left. The group is deleted only on that yes. If the server can't be reached, isn't there or refuses, or the page is still with the owner before and this person isn't on its list, the deletion stops and says so. A page made for another group is left alone.

**Deleting an account.** If it's the page's owner, the page goes and other people's articles stay up as their own, without the group's name. If someone was named to take it over, the offer goes with their account.

## A group doc as an article
"Publish as an article…" copies the doc's saved text into the article screen, with synced blocks as text and without attachments. Anyone who can edit the doc can do this. Nothing is kept until they save or publish, and then it's a draft in their own Reader. The doc doesn't change.

## What the server learns
The group's name, its owner, who may publish, who is named to take it over, and the articles. None of it is encrypted, and the Articles page says so. The binding tells it only that a page moved to another room. It doesn't learn which room, who the other members are, or anything in chats and docs. Readers see the group's name and the writer's username. Other people can't ask who may publish.

## Known limits
- The list follows the group only when the owner's phone opens Totality. Until then someone who stopped being an admin can still publish. The owner can also switch them off by hand, which counts at once.
- The server believes the page's owner about who is an admin. An altered app could put anyone on its own page's list, but never on another group's.
- Two groups can have the same name, or a well-known one. The username is what tells readers who wrote it.
- After a handover the page waits for the old owner's phone to open Totality. If it never does, the page stays theirs until their account goes. A block between the two also makes the server refuse the offer. The new owner can publish meanwhile only if they were on the list.
- In that time a new owner who isn't on the list can't delete the group.
- A new owner who already has 20 pages can't take another until they turn one off. The page waits with the owner before.
- After more than one handover, a phone that kept nothing about them and has left the old rooms may never be able to tell whose page it is. Articles can't be changed and the group can't be deleted from that phone until the page has moved.
- The server can't check that a handover is finished. The old owner's phone does, so an altered app could give away its own page early, but nobody else's.
- Someone who joins learns the page when the owner's phone next opens Totality. Until then theirs says Articles are off.
- Someone allowed to take articles down can tell that there are some they can't see, and how many.
- Copies readers saved, and mail already opened, stay after an article is taken down.

## Order to go live
Database, then website, then app. Older apps keep publishing and reading as before: they don't show the group's name, only the writer. The new app on an old server offers no groups. `scripts/rollback-group-articles.sql` undoes the database part and leaves the articles up as their writers' own.
