-- aa/data/world_quests/wq_24.lua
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
  mapId = 24,
  q = {
    [86841]={i=0,o={{t=0,id=246279,n=1,s="wh",c={2298,-5336,91,25}},{t=1,id=237518,n=1,s="wh",c={2484,-5420,49,25}},{t=1,id=237513,n=1,s="wh",c={2440,-5465,49,25}},{t=1,id=237519,n=1,s="wh",c={2524,-5474,53,25}},{t=1,id=237574,n=1,s="wh",c={2469,-5492,49,25}},{t=1,id=237573,n=1,s="wh",c={2495,-5504,53,25}},{t=0,id=253566,n=1,s="wh"},{t=0,id=254057,n=1,s="wh"},{t=0,id=241255,n=1,s="wh"}},c={2411,-5420,70,113}},
  },
}
