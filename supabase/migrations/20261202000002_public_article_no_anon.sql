-- No public function is callable by anon (scripts/check-schema-invariants.sql). Articles aren't
-- approved or merged yet, so the website article page waits for a reviewed design.
revoke execute on function public.public_article(text, uuid) from anon;
