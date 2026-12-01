-- Run after the migration, Edge Function and Vault secrets are in place.
-- Enable pg_cron and pg_net in the project first.
do $$
begin
  if (select count(*) from vault.decrypted_secrets
      where name in ('catio_push_dispatch_url','catio_push_dispatch_secret')) <> 2 then
    raise exception 'Set the turn push URL and dispatch secret in Vault first';
  end if;
end
$$;

select cron.schedule('catio-farkle-turn-push', '15 seconds', $job$
  select net.http_post(
    url := (select decrypted_secret from vault.decrypted_secrets
            where name='catio_push_dispatch_url'),
    headers := jsonb_build_object(
      'Content-Type','application/json',
      'Authorization','Bearer ' || (select decrypted_secret from vault.decrypted_secrets
                                    where name='catio_push_dispatch_secret')),
    body := '{}'::jsonb,
    timeout_milliseconds := 12000
  ) where exists (select 1 from blitz_v2.turn_push_events);
$job$);
