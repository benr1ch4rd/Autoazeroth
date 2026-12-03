-- aa/data/world_quests/wq_199.lua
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
  mapId = 199,
  q = {
    [11771]={i=0,o={{t=2,id=187959,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-3111,-2722,0,25}},
    [11847]={i=0,o={{t=0,id=25930,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-3115,-2730,0,25}},
    [28913]={i=0,o={{t=2,id=207985,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-3376,-2221,94,25}},
    [28914]={i=0,o={{t=2,id=207986,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-3124,-1661,94,25}},
    [28926]={i=0,o={{t=0,id=51586,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-3365,-2227,92,25}},
    [28927]={i=0,o={{t=0,id=51587,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-3146,-1672,92,25}},
  },
}
