-- A private doc's "Web page": it's published by a person, not a group, so there is no group name to show.
-- The length check stays for the pages that have one. No new right for anyone: the same grants and row
-- level security as before, and the public page shows the publisher's @username either way.
-- (Reading, writing and deleting published pages is unchanged; see 20261218000001_publishing.sql.)
alter table public.published_pages alter column group_name drop not null;
