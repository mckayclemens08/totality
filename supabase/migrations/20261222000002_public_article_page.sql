-- The website's public article page (owner approved its mockup, 2026-12-22). It was closed on 2026-12-02 to
-- wait for that. The function returns only articles that are public, published, and from an account that
-- isn't private, and only their published fields.
grant execute on function public.public_article(text, uuid) to anon;
