-- aa/data/world_quests/wq_390.lua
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
  mapId = 390,
  q = {
    [31001]={i=0,o={{t=3,id=62166,n=1,s="tdb"}},c={649,2123,369,25}},
    [32246]={i=0,o={{t=0,id=64610,n=1,s="wh"},{t=1,id=211279,n=1,s="wh"}},c={965,360,452,25}},
    [32249]={i=0,o={{t=0,id=64566,n=1,s="wh"},{t=1,id=211279,n=1,s="wh"}},c={1517.5,911.5,474,45.5}},
    [32496]={i=0,o={{t=2,id=217852,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={1380,511,458,25}},
    [32503]={i=0,o={{t=2,id=217851,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={1319,457,458,25}},
    [33232]={i=0,o={{t=1,id=104110,n=1,s="wh"}},c={1388,438,549,25}},
    [58438]={i=109,o={{t=0,id=161116,n=1,s="tdb"},{t=0,id=161287,n=1,s="tdb"}},c={1581,726,0,25}},
    [58439]={i=109,o={{t=0,id=161339,n=1,s="tdb"},{t=0,id=161295,n=1,s="tdb"}},c={1581,726,0,25}},
    [58442]={i=109,o={{t=0,id=161296,n=1,s="tdb"},{t=0,id=161338,n=1,s="tdb"}},c={1581,726,0,25}},
  },
}
