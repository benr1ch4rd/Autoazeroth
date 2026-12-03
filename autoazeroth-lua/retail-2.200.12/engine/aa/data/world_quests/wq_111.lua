-- aa/data/world_quests/wq_111.lua
-- GENERATED from client build 68887 + TrinityCore TDB + Wowhead.
-- do not hand-edit -- regenerate with: python tools/wq_pack.py
--
-- Schema:  q[questId] = { i = questInfoId,
--                         o = { { t=type, id=objectId, n=amount,
--                                 s=source, c={x,y,z,radius} }, ... },
--                         c = { x, y, z, radius } }   -- quest-level fallback
--
-- Objective types: 0 Monster  1 Item  2 GameObject  3 TalkTo  19 AreaTriggerEnter
-- Sources: wh = Wowhead, tdb = TrinityCore
--
-- NO NAMES BY DESIGN. Names carry non-ASCII and check_ascii.py is a deploy
-- gate; the IDs are what the engine matches on. Do not add a name field.
--
-- This module returns a data table directly. It does not need an engine
-- handle or any other vararg.
return {
  build = 68887,
  mapId = 111,
  q = {
    [11354]={i=85,o={{t=1,id=33833,n=1,s="tdb"}},c={-1547,3500,50,25}},
    [11362]={i=85,o={{t=1,id=33814,n=1,s="tdb"}},c={-733,2535,-32,25}},
    [11368]={i=85,o={{t=1,id=33821,n=1,s="tdb"}},c={-1037,2244,-15,25}},
    [11369]={i=85,o={{t=1,id=33826,n=1,s="tdb"}},c={-825,2582,-6,25}},
    [11370]={i=85,o={{t=1,id=33827,n=1,s="tdb"}},c={-944,2302,-16,25}},
    [11372]={i=85,o={{t=1,id=33834,n=1,s="tdb"}},c={-874,2721,-7,25}},
    [11373]={i=85,o={{t=1,id=33835,n=1,s="tdb"}},c={-1793,5154,-40,25}},
    [11375]={i=85,o={{t=1,id=33840,n=1,s="tdb"}},c={-975,2329,-12,25}},
    [11382]={i=85,o={{t=1,id=33858,n=1,s="tdb"}},c={-1793,5154,-40,25}},
    [11383]={i=81,o={{t=0,id=17839,n=4,s="tdb"}},c={-1798,5149,-40,25}},
    [11384]={i=85,o={{t=1,id=33859,n=1,s="tdb"}},c={-864,2774,-34,25}},
    [11385]={i=81,o={{t=0,id=19505,n=6,s="tdb"}},c={-1798,5149,-40,25}},
    [11386]={i=85,o={{t=1,id=33860,n=1,s="tdb"}},c={-1793,5154,-40,25}},
    [11387]={i=81,o={{t=0,id=19735,n=5,s="tdb"}},c={-1798,5149,-40,25}},
    [11388]={i=85,o={{t=1,id=33861,n=1,s="tdb"}},c={-673,2486,2,25}},
    [11499]={i=85,o={{t=1,id=34160,n=1,s="tdb"}},c={-822,2671,-28,25}},
    [11500]={i=81,o={{t=0,id=24697,n=4,s="tdb"}},c={-1798,5149,-40,25}},
    [11886]={i=0,o={{t=1,id=35277,n=1,s="tdb"}},c={-1741,5343,-12,25}},
    [11964]={i=0,o={{t=1,id=35725,n=1,s="tdb"}},c={-1752,5333,-12,25}},
    [11966]={i=0,o={{t=1,id=35725,n=1,s="tdb"}},c={-1753,5323,-12,25}},
  },
}
