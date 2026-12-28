drop policy "Managers can read department profiles" on public.profiles;
drop policy "Users can read their own profile or super admins can read all" on public.profiles;
create policy "Users managers and super admins read permitted profiles" on public.profiles
  for select to authenticated
  using (
    id = (select auth.uid())
    or (select public.has_role((select auth.uid()), 'super_admin'))
    or ((select public.has_role((select auth.uid()), 'manager')) and department_id = (select public.current_user_department()))
  );

create table public.import_jobs (
  id uuid primary key default gen_random_uuid(),
  file_name text not null,
  file_type text not null,
  department_id uuid references public.departments(id) on delete set null,
  uploaded_by uuid not null references public.profiles(id) on delete restrict,
  original_row_count integer not null default 0,
  imported_row_count integer not null default 0,
  duplicate_row_count integer not null default 0,
  error_row_count integer not null default 0,
  created_at timestamptz not null default now()
);
create index import_jobs_department_date_idx on public.import_jobs (department_id, created_at desc, id);
create index import_jobs_uploaded_by_idx on public.import_jobs (uploaded_by);
grant select on public.import_jobs to authenticated;
grant all on public.import_jobs to service_role;
alter table public.import_jobs enable row level security;
create policy "Managers see their imports and super admins see all" on public.import_jobs
  for select to authenticated
  using (
    (select public.has_role((select auth.uid()), 'super_admin'))
    or ((select public.has_role((select auth.uid()), 'manager')) and department_id = (select public.current_user_department()))
  );

create table public.import_rows (
  id uuid primary key default gen_random_uuid(),
  import_job_id uuid not null references public.import_jobs(id) on delete cascade,
  row_number integer not null,
  raw_data jsonb not null default '{}'::jsonb,
  outcome text not null,
  error_message text,
  client_id uuid references public.clients(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (import_job_id, row_number)
);
create index import_rows_import_job_id_idx on public.import_rows (import_job_id, row_number);
create index import_rows_client_id_idx on public.import_rows (client_id);
grant select on public.import_rows to authenticated;
grant all on public.import_rows to service_role;
alter table public.import_rows enable row level security;
create policy "Managers and super admins read import rows" on public.import_rows
  for select to authenticated
  using (
    exists (
      select 1 from public.import_jobs jobs
      where jobs.id = import_job_id
        and (
          (select public.has_role((select auth.uid()), 'super_admin'))
          or ((select public.has_role((select auth.uid()), 'manager')) and jobs.department_id = (select public.current_user_department()))
        )
    )
  );

create or replace function public.import_client_batch(p_file_name text, p_file_type text, p_rows jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := (select auth.uid());
  v_department_id uuid;
  v_is_admin boolean;
  v_is_manager boolean;
  v_job_id uuid;
  v_record jsonb;
  v_raw jsonb;
  v_company text;
  v_email text;
  v_phone text;
  v_contact text;
  v_custom jsonb;
  v_client_id uuid;
  v_imported integer := 0;
  v_duplicates integer := 0;
  v_errors integer := 0;
  v_row_number integer := 0;
  v_error text;
begin
  if v_uid is null then raise exception 'Sign in is required.'; end if;
  v_is_admin := (select public.has_role(v_uid, 'super_admin'));
  v_is_manager := (select public.has_role(v_uid, 'manager'));
  if not v_is_admin and not v_is_manager then raise exception 'Only managers and super admins can import clients.'; end if;
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' then raise exception 'Import rows must be a JSON array.'; end if;
  if jsonb_array_length(p_rows) > 5000 then raise exception 'Import up to 5,000 rows at a time.'; end if;
  if length(trim(coalesce(p_file_name, ''))) = 0 then raise exception 'A source file name is required.'; end if;
  v_department_id := case when v_is_admin then null else (select public.current_user_department()) end;
  if not v_is_admin and v_department_id is null then raise exception 'Your account needs a department before importing clients.'; end if;

  insert into public.import_jobs (file_name, file_type, department_id, uploaded_by, original_row_count)
  values (left(p_file_name, 255), left(coalesce(p_file_type, 'unknown'), 20), v_department_id, v_uid, jsonb_array_length(p_rows))
  returning id into v_job_id;

  for v_record in select value from jsonb_array_elements(p_rows) loop
    v_row_number := v_row_number + 1;
    v_raw := coalesce(v_record->'raw_data', '{}'::jsonb);
    v_company := nullif(trim(v_record->>'company_name'), '');
    v_email := nullif(lower(trim(v_record->>'email')), '');
    v_phone := nullif(trim(v_record->>'phone'), '');
    v_contact := nullif(lower(trim(coalesce(v_record->>'contact_person', ''))), '');
    v_custom := case when jsonb_typeof(v_record->'custom_fields') = 'object' then v_record->'custom_fields' else '{}'::jsonb end;
    v_error := null;

    if v_company is null then
      v_error := 'Company name is required.';
    elsif v_email is not null and v_email !~* '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' then
      v_error := 'Invalid email address.';
    end if;

    if v_error is not null then
      v_errors := v_errors + 1;
      insert into public.import_rows (import_job_id, row_number, raw_data, outcome, error_message)
      values (v_job_id, v_row_number, v_raw, 'error', v_error);
      continue;
    end if;

    if exists (
      select 1 from public.clients c
      where (v_email is not null and lower(coalesce(c.email, '')) = v_email)
        or (v_email is null and v_phone is not null and regexp_replace(coalesce(c.phone, ''), '[^0-9]', '', 'g') = regexp_replace(v_phone, '[^0-9]', '', 'g'))
        or (v_email is null and v_phone is null and v_contact is not null and lower(c.company_name) = lower(v_company) and lower(coalesce(c.contact_person, '')) = v_contact)
    ) then
      v_duplicates := v_duplicates + 1;
      insert into public.import_rows (import_job_id, row_number, raw_data, outcome, error_message)
      values (v_job_id, v_row_number, v_raw, 'duplicate', 'A matching client already exists.');
      continue;
    end if;

    insert into public.clients (
      company_name, contact_person, email, secondary_email, phone, whatsapp, website,
      linkedin_url, country, city, address, industry, business_category, job_title,
      company_size, estimated_budget, lead_source, lead_status, assigned_employee_id,
      custom_fields, notes, created_by, department_id
    ) values (
      v_company, nullif(trim(v_record->>'contact_person'), ''), v_email,
      nullif(trim(v_record->>'secondary_email'), ''), v_phone,
      nullif(trim(v_record->>'whatsapp'), ''), nullif(trim(v_record->>'website'), ''),
      nullif(trim(v_record->>'linkedin_url'), ''), nullif(trim(v_record->>'country'), ''),
      nullif(trim(v_record->>'city'), ''), nullif(trim(v_record->>'address'), ''),
      nullif(trim(v_record->>'industry'), ''), nullif(trim(v_record->>'business_category'), ''),
      nullif(trim(v_record->>'job_title'), ''), nullif(trim(v_record->>'company_size'), ''),
      case when coalesce(trim(v_record->>'estimated_budget'), '') ~ '^[0-9]+(\.[0-9]+)?$' then (v_record->>'estimated_budget')::numeric else null end,
      nullif(trim(v_record->>'lead_source'), ''), coalesce(nullif(trim(v_record->>'lead_status'), ''), 'New Lead'),
      null, v_custom, nullif(trim(v_record->>'notes'), ''), v_uid, v_department_id
    ) returning id into v_client_id;
    v_imported := v_imported + 1;
    insert into public.import_rows (import_job_id, row_number, raw_data, outcome, client_id)
    values (v_job_id, v_row_number, v_raw, 'imported', v_client_id);
  end loop;

  update public.import_jobs
  set imported_row_count = v_imported, duplicate_row_count = v_duplicates, error_row_count = v_errors
  where id = v_job_id;

  return jsonb_build_object('import_job_id', v_job_id, 'total_rows', v_row_number, 'imported', v_imported, 'duplicates', v_duplicates, 'errors', v_errors);
end;
$$;
revoke execute on function public.import_client_batch(text, text, jsonb) from public, anon;
grant execute on function public.import_client_batch(text, text, jsonb) to authenticated, service_role;