-- 0070 — Grant the action permissions that no role ever held.
--
-- 0008 seeded the catalogue and then granted role defaults. The `.view` keys
-- were all covered; eighteen action keys were not, so `fn_require` rejected
-- every caller except Super Admin. Adding a customer or an employee, voiding an
-- invoice, reversing a transaction and adjusting stock were all unreachable
-- from the UI for the business roles that own them — the button rendered and
-- the RPC answered E_FORBIDDEN.
--
-- This file only adds defaults to the system role templates. Per-user grants
-- and denies stay independent, and every later change still goes through
-- rpc_assign_role_permission and lands in the audit log.
--
-- Eleven of the eighteen are enforced by an RPC or a storage policy today. The
-- remaining seven (employee.payterms.manage, employee.document.upload,
-- employee.document.view, expense.edit, inventory.adjust,
-- inventory.warehouse.manage) are catalogued but not yet referenced by any
-- function; they are granted here so the feature that uses them is not dead on
-- arrival. Grants are harmless while nothing checks the key.

begin;

insert into public.role_permissions (role_id, permission_key)
select r.id, v.permission_key
  from (values
    -- Customers: the owner and the accountant maintain the master file;
    -- archiving a customer stays with the owner.
    ('admin',              'customer.create'),
    ('factory_manager',    'customer.create'),
    ('accountant',         'customer.create'),

    ('admin',              'customer.edit'),
    ('factory_manager',    'customer.edit'),
    ('accountant',         'customer.edit'),

    ('admin',              'customer.delete'),
    ('factory_manager',    'customer.delete'),

    -- Voiding a document reverses money, so it follows the permission that
    -- created the document in the first place.
    ('admin',              'customer.invoice.void'),
    ('factory_manager',    'customer.invoice.void'),
    ('accountant',         'customer.invoice.void'),

    ('admin',              'customer.creditnote.void'),
    ('factory_manager',    'customer.creditnote.void'),
    ('accountant',         'customer.creditnote.void'),

    ('admin',              'customer.payment.void'),
    ('accountant',         'customer.payment.void'),

    -- Employees: hiring and termination are the owner's decision, not the
    -- accountant's. Reading the ID document follows employee.view plus the
    -- financial roles that need it for payroll.
    ('admin',              'employee.create'),
    ('factory_manager',    'employee.create'),

    ('admin',              'employee.edit'),
    ('factory_manager',    'employee.edit'),

    ('admin',              'employee.deactivate'),
    ('factory_manager',    'employee.deactivate'),

    ('admin',              'employee.payterms.manage'),
    ('factory_manager',    'employee.payterms.manage'),

    ('admin',              'employee.document.upload'),
    ('factory_manager',    'employee.document.upload'),

    ('admin',              'employee.document.view'),
    ('factory_manager',    'employee.document.view'),
    ('accountant',         'employee.document.view'),
    ('accountant_viewer',  'employee.document.view'),

    -- Money: the chart of accounts and reversals belong to whoever already
    -- posts transactions.
    ('admin',              'account.create'),
    ('accountant',         'account.create'),

    ('admin',              'account.transaction.reverse'),
    ('accountant',         'account.transaction.reverse'),

    ('admin',              'expense.edit'),
    ('accountant',         'expense.edit'),

    -- Stock corrections: the storekeeper already moves and counts stock.
    ('admin',              'inventory.adjust'),
    ('storekeeper',        'inventory.adjust'),

    ('admin',              'inventory.reverse'),
    ('storekeeper',        'inventory.reverse'),

    ('admin',              'inventory.warehouse.manage'),
    ('storekeeper',        'inventory.warehouse.manage')
  ) as v(role_code, permission_key)
  join public.roles r on r.code = v.role_code and r.is_active
  join public.permissions p on p.key = v.permission_key and p.is_active
on conflict do nothing;

commit;
