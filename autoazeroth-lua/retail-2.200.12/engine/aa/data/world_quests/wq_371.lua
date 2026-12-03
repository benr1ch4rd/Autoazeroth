-- aa/data/world_quests/wq_371.lua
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
  mapId = 371,
  q = {
    [30134]={i=0,o={{t=0,id=58564,n=1,s="wh"},{t=1,id=211279,n=1,s="wh"}},c={1872.5,-2844.5,98,307.5}},
    [78894]={i=282,o={{t=0,id=213664,n=1,s="wh"}},c={2378,-1511,0,25}},
    [83775]={i=282,o={{t=0,id=213664,n=1,s="wh"}},c={2378,-1511,0,25}},
    [83776]={i=282,o={{t=0,id=213664,n=1,s="wh"}},c={2378,-1511,0,25}},
    [83777]={i=282,o={{t=0,id=213664,n=1,s="wh"}},c={2378,-1511,0,25}},
  },
}
