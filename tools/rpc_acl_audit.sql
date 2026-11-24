-- Read-only inventory of all public-schema PostgreSQL functions and effective ACLs.
-- Safe to run in SQL Editor; contains no DML or DDL.
with function_acl as (
  select p.oid,
         bool_or(a.grantee = 0 and a.privilege_type = 'EXECUTE') as public_explicit_execute,
         bool_or(a.grantee = (select oid from pg_roles where rolname='anon')
                 and a.privilege_type = 'EXECUTE') as anon_explicit_execute,
         bool_or(a.grantee = (select oid from pg_roles where rolname='authenticated')
                 and a.privilege_type = 'EXECUTE') as authenticated_explicit_execute
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    left join lateral aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a on true
   where n.nspname = 'public' and p.prokind = 'f'
   group by p.oid
)
select p.oid::regprocedure::text as function_signature,
       p.prosecdef as security_definer,
       coalesce(array_to_string(p.proconfig, ', '), '(default search_path)') as function_config,
       has_function_privilege('anon', p.oid, 'EXECUTE') as anon_effective_execute,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') as authenticated_effective_execute,
       has_function_privilege('service_role', p.oid, 'EXECUTE') as service_role_effective_execute,
       coalesce(a.public_explicit_execute, false) as public_explicit_execute,
       coalesce(a.anon_explicit_execute, false) as anon_explicit_execute,
       coalesce(a.authenticated_explicit_execute, false) as authenticated_explicit_execute,
       position('auth.uid' in lower(pg_get_functiondef(p.oid))) > 0 as references_auth_uid,
       position('fn_require' in lower(pg_get_functiondef(p.oid))) > 0 as references_fn_require,
       position('has_permission' in lower(pg_get_functiondef(p.oid))) > 0 as references_has_permission,
       pg_get_functiondef(p.oid) as function_definition
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  left join function_acl a on a.oid = p.oid
 where n.nspname = 'public' and p.prokind = 'f'
 order by p.proname, p.oid::regprocedure::text;

-- Summary counts; note that effective EXECUTE includes PUBLIC inheritance.
select count(*) as public_functions,
       count(*) filter (where p.prosecdef) as security_definer_functions,
       count(*) filter (where has_function_privilege('anon', p.oid, 'EXECUTE')) as anon_effective_execute,
       count(*) filter (where has_function_privilege('authenticated', p.oid, 'EXECUTE')) as authenticated_effective_execute,
       count(*) filter (where p.prosecdef and has_function_privilege('anon', p.oid, 'EXECUTE')) as security_definer_anon_effective_execute,
       count(*) filter (where p.prosecdef and has_function_privilege('authenticated', p.oid, 'EXECUTE')) as security_definer_authenticated_effective_execute,
       has_schema_privilege('anon', 'public', 'USAGE') as anon_public_schema_usage,
       has_schema_privilege('authenticated', 'public', 'USAGE') as authenticated_public_schema_usage
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.prokind = 'f';
