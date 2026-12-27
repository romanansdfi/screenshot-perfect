create extension if not exists pgcrypto;

create type public.app_role as enum ('super_admin', 'manager', 'employee');

create table public.departments (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  description text,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
grant select, insert, update, delete on public.departments to authenticated;
grant all on public.departments to service_role;
alter table public.departments enable row level security;

create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null default '',
  official_email text not null unique,
  phone_number text,
  employee_id text unique,
  department_id uuid references public.departments(id) on delete set null,
  designation text,
  joining_date date,
  employment_type text,
  reporting_manager_id uuid references public.profiles(id) on delete set null,
  work_arrangement text,
  account_status text not null default 'active',
  profile_photo_url text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index profiles_department_id_idx on public.profiles (department_id);
create index profiles_reporting_manager_id_idx on public.profiles (reporting_manager_id);
grant select, insert, update on public.profiles to authenticated;
grant all on public.profiles to service_role;
alter table public.profiles enable row level security;

create table public.user_roles (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  role public.app_role not null,
  granted_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (user_id, role)
);
create index user_roles_user_id_idx on public.user_roles (user_id);
grant select on public.user_roles to authenticated;
grant all on public.user_roles to service_role;
alter table public.user_roles enable row level security;

create or replace function public.has_role(_user_id uuid, _role public.app_role)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.user_roles
    where user_id = _user_id and role = _role
  );
$$;
revoke execute on function public.has_role(uuid, public.app_role) from public, anon;
grant execute on function public.has_role(uuid, public.app_role) to authenticated, service_role;

create or replace function public.velora_handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.profiles (id, official_email, full_name)
  values (new.id, new.email, coalesce(new.raw_user_meta_data ->> 'full_name', ''))
  on conflict (id) do update set official_email = excluded.official_email;
  return new;
end;
$$;
revoke execute on function public.velora_handle_new_user() from public, anon, authenticated;
create trigger velora_auth_user_created
  after insert on auth.users
  for each row execute function public.velora_handle_new_user();

create policy "Users can read their own profile or super admins can read all" on public.profiles
  for select to authenticated
  using (id = (select auth.uid()) or (select public.has_role((select auth.uid()), 'super_admin')));
create policy "Users can create their own profile or admins can create profiles" on public.profiles
  for insert to authenticated
  with check (id = (select auth.uid()) or (select public.has_role((select auth.uid()), 'super_admin')));
create policy "Users can update their own profile or admins can update profiles" on public.profiles
  for update to authenticated
  using (id = (select auth.uid()) or (select public.has_role((select auth.uid()), 'super_admin')))
  with check (id = (select auth.uid()) or (select public.has_role((select auth.uid()), 'super_admin')));

create policy "Users can read their own role or super admins can read all" on public.user_roles
  for select to authenticated
  using (user_id = (select auth.uid()) or (select public.has_role((select auth.uid()), 'super_admin')));
create policy "Super admins can assign roles" on public.user_roles
  for insert to authenticated
  with check ((select public.has_role((select auth.uid()), 'super_admin')));
create policy "Super admins can update roles" on public.user_roles
  for update to authenticated
  using ((select public.has_role((select auth.uid()), 'super_admin')))
  with check ((select public.has_role((select auth.uid()), 'super_admin')));
create policy "Super admins can remove roles" on public.user_roles
  for delete to authenticated
  using ((select public.has_role((select auth.uid()), 'super_admin')));

create policy "Signed in users can read departments" on public.departments
  for select to authenticated
  using (true);
create policy "Super admins and managers can create departments" on public.departments
  for insert to authenticated
  with check ((select public.has_role((select auth.uid()), 'super_admin')) or (select public.has_role((select auth.uid()), 'manager')));
create policy "Super admins and managers can update departments" on public.departments
  for update to authenticated
  using ((select public.has_role((select auth.uid()), 'super_admin')) or (select public.has_role((select auth.uid()), 'manager')))
  with check ((select public.has_role((select auth.uid()), 'super_admin')) or (select public.has_role((select auth.uid()), 'manager')));
create policy "Super admins can delete departments" on public.departments
  for delete to authenticated
  using ((select public.has_role((select auth.uid()), 'super_admin')));

create table public.clients (
  id uuid primary key default gen_random_uuid(),
  company_name text not null,
  contact_person text,
  email text,
  secondary_email text,
  phone text,
  whatsapp text,
  website text,
  linkedin_url text,
  country text,
  city text,
  address text,
  industry text,
  business_category text,
  job_title text,
  company_size text,
  estimated_budget numeric,
  lead_source text,
  lead_status text not null default 'New Lead',
  assigned_employee_id uuid references public.profiles(id) on delete set null,
  custom_fields jsonb not null default '{}'::jsonb,
  notes text,
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index clients_assigned_employee_id_idx on public.clients (assigned_employee_id);
create index clients_lead_status_idx on public.clients (lead_status);
create index clients_created_at_idx on public.clients (created_at desc, id);
grant select, insert, update, delete on public.clients to authenticated;
grant all on public.clients to service_role;
alter table public.clients enable row level security;
create policy "Employees can read assigned clients and managers can read all" on public.clients
  for select to authenticated
  using (assigned_employee_id = (select auth.uid()) or (select public.has_role((select auth.uid()), 'manager')) or (select public.has_role((select auth.uid()), 'super_admin')));
create policy "Authorized roles can add clients" on public.clients
  for insert to authenticated
  with check ((select public.has_role((select auth.uid()), 'super_admin')) or (select public.has_role((select auth.uid()), 'manager')));
create policy "Authorized roles can update visible clients" on public.clients
  for update to authenticated
  using (assigned_employee_id = (select auth.uid()) or (select public.has_role((select auth.uid()), 'manager')) or (select public.has_role((select auth.uid()), 'super_admin')))
  with check (assigned_employee_id = (select auth.uid()) or (select public.has_role((select auth.uid()), 'manager')) or (select public.has_role((select auth.uid()), 'super_admin')));
create policy "Only super admins can delete clients" on public.clients
  for delete to authenticated
  using ((select public.has_role((select auth.uid()), 'super_admin')));

create table public.tasks (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  description text,
  category text,
  priority text not null default 'Medium',
  status text not null default 'Assigned',
  start_date date,
  due_date date,
  assigned_to uuid references public.profiles(id) on delete set null,
  department_id uuid references public.departments(id) on delete set null,
  created_by uuid references public.profiles(id) on delete set null,
  completion_percent integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index tasks_assigned_to_created_idx on public.tasks (assigned_to, created_at desc, id);
create index tasks_department_id_idx on public.tasks (department_id);
create index tasks_due_date_idx on public.tasks (due_date);
grant select, insert, update, delete on public.tasks to authenticated;
grant all on public.tasks to service_role;
alter table public.tasks enable row level security;
create policy "Employees can read own tasks and managers can read all" on public.tasks
  for select to authenticated
  using (assigned_to = (select auth.uid()) or (select public.has_role((select auth.uid()), 'manager')) or (select public.has_role((select auth.uid()), 'super_admin')));
create policy "Managers can create tasks" on public.tasks
  for insert to authenticated
  with check ((select public.has_role((select auth.uid()), 'manager')) or (select public.has_role((select auth.uid()), 'super_admin')));
create policy "Employees update own tasks and managers update any" on public.tasks
  for update to authenticated
  using (assigned_to = (select auth.uid()) or (select public.has_role((select auth.uid()), 'manager')) or (select public.has_role((select auth.uid()), 'super_admin')))
  with check (assigned_to = (select auth.uid()) or (select public.has_role((select auth.uid()), 'manager')) or (select public.has_role((select auth.uid()), 'super_admin')));
create policy "Managers can delete tasks" on public.tasks
  for delete to authenticated
  using ((select public.has_role((select auth.uid()), 'manager')) or (select public.has_role((select auth.uid()), 'super_admin')));

insert into public.departments (name, description) values
  ('Software Development', 'Product engineering and software delivery'),
  ('Business Development', 'Client relationships and business growth'),
  ('Sales & Marketing', 'Sales operations and go-to-market activity'),
  ('Human Resources', 'People, hiring, and employee services'),
  ('Digital Marketing', 'Digital campaigns and audience growth'),
  ('AI & Technology', 'AI, data, and emerging technology'),
  ('Training & Operations', 'Internal enablement and business operations')
on conflict (name) do nothing;