-- Rooms made since room version 12 are "!" and a 43-character hash, with no ":server" part. The first check
-- refused them, so no invite link could be made for a newer group.
alter table private.group_invite_links drop constraint group_invite_links_group_room_id_check;
alter table private.group_invite_links add constraint group_invite_links_group_room_id_check
  check (group_room_id ~ '^!([^:\s]+:[^\s]+|[A-Za-z0-9_-]{43})$' and char_length(group_room_id) between 4 and 255);
