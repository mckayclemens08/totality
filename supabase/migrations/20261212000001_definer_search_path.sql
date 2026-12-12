-- Security-definer functions run with an empty search path, like every other one, so nothing created in
-- public could ever shadow a name they use. Their bodies already name every table by schema.
alter function public.pairing_slots_guard() set search_path = '';
alter function public.current_session_id() set search_path = '';
alter function public.browser_check_in(text) set search_path = '';
alter function public.browser_set_matrix_device(text) set search_path = '';
alter function public.browser_forget() set search_path = '';
alter function public.my_browsers() set search_path = '';
alter function public.remove_browser(uuid) set search_path = '';
