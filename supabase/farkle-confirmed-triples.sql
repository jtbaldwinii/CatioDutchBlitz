create or replace function blitz_v2.farkle_dice_points(dice integer[])
returns integer language plpgsql immutable set search_path='' as $$
declare
  counts integer[] := array[0,0,0,0,0,0];
  face integer;
  n integer;
  singles integer;
  score integer := 0;
  face_score integer;
  special integer;
begin
  if cardinality(dice) not between 1 and 6 then return null; end if;
  foreach face in array dice loop
    if face is null or face not between 1 and 6 then return null; end if;
    counts[face] := counts[face]+1;
  end loop;
  if cardinality(dice)=6 then
    special := case
      when counts=array[1,1,1,1,1,1] then 1500
      when (select count(*) from unnest(counts) c where c=2)=3 then 1500
      when 4=any(counts) and 2=any(counts) then 1500
      when (select count(*) from unnest(counts) c where c=3)=2 then 2500
    end;
  end if;
  for face in 1..6 loop
    n := counts[face];
    if n=0 then continue; end if;
    singles := case face when 1 then 100 when 5 then 50 else 0 end;
    if singles=0 and n<3 then return special; end if;
    face_score := case n when 3 then case when face=1 then n*singles else face*100 end when 4 then 1000 when 5 then 2000 when 6 then 3000 else n*singles end;
    score := score+face_score;
  end loop;
  return greatest(score,special);
end
$$;
