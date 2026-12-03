-- aa/data/world_quests/wq_2541.lua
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
  mapId = 2541,
  q = {
    [86903]={i=0,o={{t=0,id=253127,n=1,s="wh"},{t=0,id=248517,n=1,s="wh"},{t=0,id=253157,n=1,s="wh"},{t=1,id=254838,n=1,s="wh",c={28,36,0,25}},{t=0,id=250262,n=1,s="wh"},{t=0,id=258899,n=1,s="wh"},{t=2,id=584421,n=4,s="wh",c={36,54,0.5,25}},{t=0,id=250268,n=1,s="wh"},{t=0,id=250270,n=1,s="wh"},{t=0,id=253391,n=1,s="wh",c={35,52,0,25}}},c={32.5,46,0.5,25}},
    [91787]={i=0,o={{t=0,id=253454,n=1,s="wh"}},c={35,52,0,25}},
  },
}
