-- aa/data/world_quests/wq_2424.lua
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
  mapId = 2424,
  q = {
    [86837]={i=0,o={{t=0,id=237565,n=1,s="wh"},{t=0,id=244644,n=1,s="wh"}},c={10790,-4626,35,25}},
    [86838]={i=0,o={{t=0,id=237563,n=1,s="wh",c={11018,-4612,34,34}},{t=0,id=242609,n=1,s="wh"},{t=0,id=242614,n=1,s="wh"},{t=0,id=248317,n=1,s="wh"},{t=0,id=248323,n=1,s="wh"}},c={10918,-4612,34.5,128}},
    [86839]={i=0,o={{t=0,id=253943,n=1,s="wh"},{t=0,id=240240,n=1,s="wh",c={10790,-4626,35,25}},{t=0,id=237273,n=1,s="wh"}},c={10815.5,-4618,57,25.5}},
    [86845]={i=0,o={{t=0,id=237511,n=1,s="wh",c={10774,-4615,35,25}},{t=0,id=264111,n=1,s="wh"},{t=0,id=248052,n=1,s="wh",c={10772,-4613,35,25}},{t=0,id=245207,n=1,s="wh"},{t=0,id=238072,n=1,s="wh"}},c={10773,-4614,35,25}},
    [86902]={i=0,o={{t=0,id=248305,n=1,s="wh"},{t=0,id=248408,n=1,s="wh"},{t=0,id=248323,n=1,s="wh",c={10990,-4583,34,25}},{t=0,id=248326,n=1,s="wh",c={10999,-4617,34,32}},{t=0,id=248322,n=1,s="wh"},{t=0,id=248321,n=1,s="wh"},{t=0,id=239623,n=1,s="wh"}},c={10892,-4616,34.5,118}},
    [92136]={i=0,o={{t=0,id=237602,n=1,s="wh"},{t=0,id=246427,n=1,s="wh"},{t=0,id=250066,n=1,s="wh"}},c={10774,-4615,35,25}},
  },
}
