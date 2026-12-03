-- aa/data/world_quests/wq_13.lua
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
  mapId = 13,
  q = {
    [88771]={i=0,o={{t=0,id=239370,n=3,s="wh"}},c={6751,-6330,320,25}},
    [88772]={i=0,o={{t=0,id=248150,n=5,s="wh"}},c={6780,-6371,320,25}},
    [88804]={i=0,o={{t=0,id=239507,n=1,s="wh"}},c={6870,-6373,320,25}},
    [90128]={i=0,o={{t=0,id=242252,n=5,s="wh"}},c={6751,-6330,320,25}},
    [91429]={i=0,o={{t=0,id=248155,n=1,s="wh"}},c={5994,-5005,195,25}},
  },
}
