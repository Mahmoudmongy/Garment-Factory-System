begin;
select plan(5);

select is((select file_size_limit from storage.buckets where id='order-models'),
          6291456::bigint, 'model image bucket enforces a 6 MiB upload limit');
select is((select allowed_mime_types from storage.buckets where id='order-models'),
          array['image/jpeg','image/png','image/webp']::text[],
          'model image bucket allows only JPEG, PNG and WebP');
select ok(not (select public from storage.buckets where id='order-models'),
          'model image bucket remains private');

select ok((select relrowsecurity from pg_class where oid='storage.objects'::regclass),
          'storage.objects row-level security is enabled');
select is((select count(*)::integer from pg_policies
            where schemaname='storage' and tablename='objects'
              and policyname in ('order_models_read','order_models_write','order_models_update','order_models_delete')),
          4, 'model image storage has separate read, upload, replace and delete policies');

select * from finish();
rollback;
