-- aa/data/world_quests/wq_2432.lua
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
  mapId = 2432,
  q = {
    [89440]={i=0,o={{t=0,id=244094,n=20,s="wh"},{t=0,id=244096,n=1,s="wh"}},c={11345,-4779,0,25}},
    [89441]={i=0,o={{t=0,id=242421,n=1,s="wh"},{t=0,id=242454,n=1,s="wh"}},c={10737,-4133,0,25}},
    [90849]={i=0,o={{t=0,id=246280,n=1,s="wh"},{t=0,id=246302,n=1,s="wh"}},c={11457,-4152,6,25}},
  },
}
