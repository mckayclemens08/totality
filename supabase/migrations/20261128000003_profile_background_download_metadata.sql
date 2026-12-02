-- Hosted Storage checks object metadata before serving a private download.
alter policy background_read on storage.objects using (
  bucket_id = 'profile-backgrounds'
  and storage.allow_any_operation(array['object.get_authenticated', 'object.get_authenticated_info'])
  and exists (
    select 1 from public.profiles p
    where p.background_key = storage.objects.name and not private.social_hidden(p.id)
  )
);
