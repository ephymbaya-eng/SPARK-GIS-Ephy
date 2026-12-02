-- PostgreSQL role administration. Select only the intended block in DBeaver.
-- Review the database, role names, schema names and required privileges first.
-- password1, password2, etc. are example placeholders, not usable passwords.
-- Replace them with unique secrets before running CREATE ROLE. DBeaver or
-- database query logs may retain SQL containing passwords.

-- 1. Create login roles. Each statement creates one account and sets its
-- initial password. Run only for accounts that do not already exist.
CREATE ROLE neil4 WITH LOGIN PASSWORD 'password1';
CREATE ROLE aufa1 WITH LOGIN PASSWORD 'password2';
CREATE ROLE phil6 WITH LOGIN PASSWORD 'password3';
CREATE ROLE mauricio8 WITH LOGIN PASSWORD 'password4';
CREATE ROLE junkai9 WITH LOGIN PASSWORD 'password5';
CREATE ROLE tharshiny10 WITH LOGIN PASSWORD 'password6';
CREATE ROLE iman11 WITH LOGIN PASSWORD 'password7';
CREATE ROLE ephantus12 WITH LOGIN PASSWORD 'password8';
CREATE ROLE alice13 WITH LOGIN PASSWORD 'password9';
CREATE ROLE vivek14 WITH LOGIN PASSWORD 'password10';
CREATE ROLE sanjay15 WITH LOGIN PASSWORD 'password11';

-- Admin query: Create the shared group role once, if it does not exist.
CREATE ROLE smec_gis NOLOGIN;

-- 2. Add the new login role to the existing smec_gis group.
-- Membership lets the user receive privileges granted to the group.
GRANT smec_gis TO neil4;
-- Add separate GRANT statements for other approved members.

-- Admin query: Grant the group access to an existing schema.
-- Replace new_schema with the actual schema name before running these lines.
-- USAGE permits name resolution; CREATE permits members to create objects.
GRANT USAGE ON SCHEMA new_schema TO smec_gis;
GRANT CREATE ON SCHEMA new_schema TO smec_gis;

-- Admin query: Permit reading existing tables and using existing sequences.
-- Review additional INSERT, UPDATE, DELETE or sequence UPDATE separately.
GRANT SELECT ON ALL TABLES IN SCHEMA new_schema TO smec_gis;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA new_schema TO smec_gis;

-- Admin query: Grant read access to this view after confirming its schema.
GRANT SELECT ON balui.summary_view TO smec_gis;

-- Admin query: Let smec_gis read future tables created by these roles in balui.
-- This does not grant access to existing tables. Confirm the creator list
-- and run as a role authorised to change their default privileges.
ALTER DEFAULT PRIVILEGES
  FOR ROLE godfrey3, junkai9, maslah7, mauricio8, neil4, phil6,
           tharshiny10, tom2
  IN SCHEMA balui
  GRANT SELECT ON TABLES TO smec_gis;

-- Admin query: Show the role used by the current database session.
SELECT CURRENT_ROLE;

-- Admin query: List database roles and whether each can log in.
SELECT rolname, rolcanlogin
FROM pg_catalog.pg_roles
ORDER BY rolname;

-- Admin query: Show memberships held by login roles.
SELECT r.rolname AS username, parent.rolname AS member_of
FROM pg_catalog.pg_roles AS r
JOIN pg_catalog.pg_auth_members AS m ON m.member = r.oid
JOIN pg_catalog.pg_roles AS parent ON parent.oid = m.roleid
WHERE r.rolcanlogin
ORDER BY username, member_of;

-- Admin query: List direct table grants to smec_gis in balui.
SELECT table_schema, table_name, privilege_type
FROM information_schema.role_table_grants
WHERE grantee = 'smec_gis'
  AND table_schema = 'balui'
ORDER BY table_schema, table_name, privilege_type;

-- Admin query: Check whether neil4 can use or create objects in trusan.
SELECT pg_catalog.has_schema_privilege('neil4', 'trusan', 'CREATE') AS can_create,
       pg_catalog.has_schema_privilege('neil4', 'trusan', 'USAGE') AS can_use;

-- Admin query: Show stored default privilege entries and their owning roles.
SELECT pg_catalog.pg_get_userbyid(d.defaclrole) AS grantor,
       n.nspname AS schema_name,
       CASE d.defaclobjtype
         WHEN 'r' THEN 'tables'
         WHEN 'S' THEN 'sequences'
         WHEN 'f' THEN 'functions'
         WHEN 'T' THEN 'types'
         WHEN 'n' THEN 'schemas'
       END AS object_type,
       d.defaclacl AS privileges
FROM pg_catalog.pg_default_acl AS d
LEFT JOIN pg_catalog.pg_namespace AS n ON n.oid = d.defaclnamespace
ORDER BY grantor, schema_name, object_type;

-- Admin query: Account maintenance. Rotate credentials outside stored SQL.
-- Do not enable LOGIN on smec_gis unless it is intentionally a login role.
-- pg_stat_statements is optional; inspect it separately if installed.
