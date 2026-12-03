-- aa/data/world_quests/wq_550.lua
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
  mapId = 550,
  q = {
    [34723]={i=0,o={{t=0,id=79581,n=30,s="tdb"},{t=2,id=230653,n=12,s="tdb"},{t=0,id=79651,n=1,s="tdb"},{t=0,id=79588,n=1,s="tdb"}},c={2102,7039,0,25}},
    [35379]={i=0,o={{t=0,id=81902,n=15,s="tdb"},{t=0,id=82205,n=1,s="tdb"},{t=0,id=82209,n=1,s="tdb"},{t=0,id=82202,n=1,s="tdb"}},c={3113,4334,0,25}},
    [37280]={i=0,o={{t=0,id=88819,n=6,s="tdb"},{t=0,id=88511,n=15,s="tdb"},{t=0,id=88361,n=1,s="tdb"}},c={3832,4812,0,25}},
  },
}
