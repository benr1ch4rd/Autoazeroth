-- aa/data/world_quests/wq_71.lua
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
  mapId = 71,
  q = {
    [11762]={i=0,o={{t=2,id=187945,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-7217,-3859,11,25}},
    [11802]={i=0,o={{t=2,id=187952,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-7123,-3657,9,25}},
    [11833]={i=0,o={{t=0,id=25916,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-7226,-3859,11,25}},
    [11838]={i=0,o={{t=0,id=25921,n=1,s="wh"},{t=1,id=23247,n=1,s="wh"}},c={-7111,-3656,10,25}},
    [84236]={i=0,o={{t=0,id=226683,n=1,s="wh"}},c={-8186,-4606,10,25}},
    [84334]={i=0,o={{t=0,id=226683,n=1,s="wh"}},c={-8186,-4606,10,25}},
    [84563]={i=0,o={{t=0,id=232404,n=1,s="wh"}},c={-8186,-4606,10,25}},
    [84755]={i=0,o={{t=0,id=232404,n=1,s="wh"}},c={-8186,-4606,10,25}},
    [85024]={i=0,o={{t=0,id=232404,n=1,s="wh"}},c={-8186,-4606,10,25}},
    [85042]={i=0,o={{t=0,id=232404,n=1,s="wh"}},c={-8186,-4606,10,25}},
    [85475]={i=0,o={{t=0,id=232406,n=1,s="wh"}},c={-8186,-4606,10,25}},
    [85502]={i=0,o={{t=0,id=232406,n=1,s="wh"}},c={-8186,-4606,10,25}},
  },
}
