begin;
select plan(3);

select is((select file_size_limit from storage.buckets where id='order-models'),
          6291456::bigint, 'model image bucket enforces a 6 MiB upload limit');
select is((select allowed_mime_types from storage.buckets where id='order-models'),
          array['image/jpeg','image/png','image/webp']::text[],
          'model image bucket allows only JPEG, PNG and WebP');
select ok(not (select public from storage.buckets where id='order-models'),
          'model image bucket remains private');

select * from finish();
rollback;
