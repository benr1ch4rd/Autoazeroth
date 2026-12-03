-- aa/data/world_quests/wq_635.lua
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
  mapId = 635,
  q = {
    [42269]={i=112,o={{t=0,id=106981,n=1,s="tdb"},{t=0,id=106984,n=1,s="tdb"},{t=0,id=106982,n=1,s="tdb"}},c={4875,506,0,25}},
    [42953]={i=136,o={{t=0,id=109195,n=1,s="tdb"}},c={4997,294,0,25}},
    [42963]={i=136,o={{t=0,id=109317,n=1,s="tdb"}},c={4720,346,0,25}},
  },
}
