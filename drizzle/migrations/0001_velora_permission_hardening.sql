create or replace function public.current_user_department()
returns uuid
language sql
stable
security definer
set search_path = public
as $$
  select department_id from public.profiles where id = (select auth.uid())
$$;
revoke execute on function public.current_user_department() from public, anon;
grant execute on function public.current_user_department() to authenticated, service_role;

create index clients_created_by_idx on public.clients (created_by);
create index tasks_created_by_idx on public.tasks (created_by);
create index user_roles_granted_by_idx on public.user_roles (granted_by);

alter table public.clients add column department_id uuid references public.departments(id) on delete set null;
create index clients_department_id_idx on public.clients (department_id);

create policy "Managers can read department profiles" on public.profiles
  for select to authenticated
  using (
    (select public.has_role((select auth.uid()), 'manager'))
    and department_id = (select public.current_user_department())
  );

drop policy "Employees can read assigned clients and managers can read all" on public.clients;
create policy "Employees read assigned clients and managers read their department" on public.clients
  for select to authenticated
  using (
    assigned_employee_id = (select auth.uid())
    or ((select public.has_role((select auth.uid()), 'manager')) and department_id = (select public.current_user_department()))
    or (select public.has_role((select auth.uid()), 'super_admin'))
  );
drop policy "Authorized roles can add clients" on public.clients;
create policy "Managers create clients in their department and super admins in any" on public.clients
  for insert to authenticated
  with check (
    ((select public.has_role((select auth.uid()), 'manager')) and department_id = (select public.current_user_department()))
    or (select public.has_role((select auth.uid()), 'super_admin'))
  );
drop policy "Authorized roles can update visible clients" on public.clients;
create policy "Owners managers or super admins update clients" on public.clients
  for update to authenticated
  using (
    assigned_employee_id = (select auth.uid())
    or ((select public.has_role((select auth.uid()), 'manager')) and department_id = (select public.current_user_department()))
    or (select public.has_role((select auth.uid()), 'super_admin'))
  )
  with check (
    assigned_employee_id = (select auth.uid())
    or ((select public.has_role((select auth.uid()), 'manager')) and department_id = (select public.current_user_department()))
    or (select public.has_role((select auth.uid()), 'super_admin'))
  );

 drop policy "Employees can read own tasks and managers can read all" on public.tasks;
create policy "Employees read own tasks and managers read their department" on public.tasks
  for select to authenticated
  using (
    assigned_to = (select auth.uid())
    or ((select public.has_role((select auth.uid()), 'manager')) and department_id = (select public.current_user_department()))
    or (select public.has_role((select auth.uid()), 'super_admin'))
  );
drop policy "Managers can create tasks" on public.tasks;
create policy "Managers create tasks in their department" on public.tasks
  for insert to authenticated
  with check (
    ((select public.has_role((select auth.uid()), 'manager')) and department_id = (select public.current_user_department()))
    or (select public.has_role((select auth.uid()), 'super_admin'))
  );
drop policy "Employees update own tasks and managers update any" on public.tasks;
create policy "Employees update own tasks and managers update department tasks" on public.tasks
  for update to authenticated
  using (
    assigned_to = (select auth.uid())
    or ((select public.has_role((select auth.uid()), 'manager')) and department_id = (select public.current_user_department()))
    or (select public.has_role((select auth.uid()), 'super_admin'))
  )
  with check (
    assigned_to = (select auth.uid())
    or ((select public.has_role((select auth.uid()), 'manager')) and department_id = (select public.current_user_department()))
    or (select public.has_role((select auth.uid()), 'super_admin'))
  );

revoke insert, update, delete on public.profiles from authenticated;
grant update (full_name, phone_number, profile_photo_url) on public.profiles to authenticated;
