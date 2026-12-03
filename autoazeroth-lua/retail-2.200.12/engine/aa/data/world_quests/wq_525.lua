-- aa/data/world_quests/wq_525.lua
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
  mapId = 525,
  q = {
    [33145]={i=0,o={{t=0,id=72953,n=8,s="tdb"},{t=0,id=73284,n=3,s="tdb"}},c={6321,3536,0,25}},
    [34501]={i=0,o={{t=0,id=78896,n=1,s="tdb"},{t=0,id=78893,n=1,s="tdb"},{t=0,id=78764,n=1,s="tdb"},{t=0,id=78758,n=10,s="tdb"}},c={7536,3458,0,25}},
    [34505]={i=0,o={{t=0,id=78791,n=10,s="tdb"},{t=0,id=78870,n=12,s="tdb"}},c={6130,5857,0,25}},
    [44580]={i=0,o={{t=0,id=114499,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={5622,3067,146,25}},
    [44583]={i=0,o={{t=2,id=259870,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={5616,3061,146,25}},
  },
}
