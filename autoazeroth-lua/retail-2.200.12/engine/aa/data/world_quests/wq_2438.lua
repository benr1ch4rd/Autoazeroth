-- aa/data/world_quests/wq_2438.lua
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
  mapId = 2438,
  q = {
    [86842]={i=0,o={{t=0,id=253953,n=1,s="wh"},{t=0,id=242627,n=1,s="wh"},{t=0,id=240714,n=1,s="wh"},{t=0,id=248044,n=1,s="wh"}},c={1067,513,3,25}},
    [86843]={i=0,o={{t=0,id=237801,n=20,s="wh"},{t=0,id=237802,n=20,s="wh"},{t=0,id=237782,n=20,s="wh"},{t=0,id=237803,n=13,s="wh"},{t=0,id=237783,n=13,s="wh"},{t=0,id=238033,n=13,s="wh"},{t=0,id=237772,n=34,s="wh"}},c={1161,525.5,8,97}},
    [86844]={i=0,o={{t=1,id=237579,n=1,s="wh",c={1097,465,0,25}},{t=0,id=246379,n=1,s="wh"},{t=1,id=237761,n=1,s="wh",c={1207,444,0,25}},{t=1,id=237576,n=1,s="wh",c={1299,550,13,25}}},c={1181.5,497,6.5,117.5}},
    [92136]={i=0,o={{t=0,id=237602,n=1,s="wh",c={1161,525.5,8,97}},{t=0,id=246427,n=1,s="wh"},{t=0,id=250066,n=1,s="wh"}},c={1161,525.5,8,97}},
  },
}
