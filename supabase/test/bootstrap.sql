-- Only for the disposable PostgreSQL cluster started by run-sql-tests.sh.
create role anon;
create role authenticated;
create role service_role;
create role supabase_admin;
create role dashboard_user;
create role authenticator;

drop schema public;
create schema extensions;
create extension pgcrypto schema extensions;
create extension "uuid-ossp" schema extensions;
