-- Preserve selection order in recorded rolls while scoring the same set of dice.
do $migration$
declare
  definition text := pg_get_functiondef('public.catio_farkle(text,jsonb,text)'::regprocedure);
  previous_clause constant text :=
    $sql$select array_agg(x::integer order by x::integer) into positions from jsonb_array_elements_text(data->'kept') x;$sql$;
  next_clause constant text :=
    $sql$select array_agg(x::integer order by tap_order) into positions
        from jsonb_array_elements_text(data->'kept') with ordinality as kept(x,tap_order);$sql$;
begin
  if strpos(definition,next_clause) > 0 then return; end if;
  if (length(definition)-length(replace(definition,previous_clause,''))) <> length(previous_clause) then
    raise exception 'Expected one matching Farkle selection clause';
  end if;
  execute replace(definition,previous_clause,next_clause);
end
$migration$;
