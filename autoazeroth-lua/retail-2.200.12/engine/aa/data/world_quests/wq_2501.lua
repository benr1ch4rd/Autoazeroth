-- aa/data/world_quests/wq_2501.lua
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
  mapId = 2501,
  q = {
    [92954]={i=81,o={{t=0,id=259421,n=1,s="wh"},{t=0,id=259396,n=1,s="wh"},{t=1,id=262791,n=1,s="wh",c={-809,-257,-35,25}}},c={-542,-257,-24,267}},
    [93575]={i=81,o={{t=0,id=248595,n=1,s="wh",c={-809,-257,-35,25}},{t=0,id=248605,n=1,s="wh",c={-261,-256,-13,25}}},c={-535,-256.5,-24,274}},
  },
}
