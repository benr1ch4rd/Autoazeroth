-- aa/data/world_quests/wq_2373.lua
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
  mapId = 2373,
  q = {
    [84424]={i=0,o={{t=0,id=229075,n=1,s="tdb",c={5752,-3024,250,25}},{t=1,id=229165,n=1,s="tdb",c={5807,-3039,212,25}},{t=0,id=229085,n=1,s="tdb",c={5812,-3033,210,25}}},c={5782,-3031.5,230,30}},
    [85026]={i=0,o={{t=0,id=167032,n=1,s="tdb"}},c={5752,-3024,250,25}},
  },
}
