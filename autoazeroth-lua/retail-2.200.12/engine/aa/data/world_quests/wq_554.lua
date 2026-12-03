-- aa/data/world_quests/wq_554.lua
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
  mapId = 554,
  q = {
    [33156]={i=0,o={{t=0,id=73353,n=1,s="wh"}},c={-523.5,-4761.5,3,150.5}},
    [33160]={i=0,o={{t=0,id=73348,n=1,s="wh"},{t=1,id=211279,n=1,s="wh"}},c={-769,-4775,3.5,144}},
    [33232]={i=0,o={{t=1,id=104110,n=1,s="wh"}},c={-422,-4611,4,25}},
  },
}
