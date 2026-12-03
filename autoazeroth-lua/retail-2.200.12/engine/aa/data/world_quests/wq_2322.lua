-- aa/data/world_quests/wq_2322.lua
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
  mapId = 2322,
  q = {
    [79200]={i=0,o={{t=0,id=223036,n=1,s="tdb",c={1433,-240,6,25}},{t=0,id=223037,n=1,s="tdb",c={1366,-211,5,25}},{t=0,id=225995,n=1,s="tdb",c={1502,-211,6,25}},{t=0,id=223038,n=1,s="tdb",c={1502,-211,6,25}}},c={1434,-143,8,119}},
    [79201]={i=0,o={{t=0,id=222568,n=1,s="tdb",c={1448,-13,13,25}},{t=0,id=222569,n=1,s="tdb",c={1418,-13,13,25}},{t=0,id=222570,n=1,s="tdb",c={1433,23,13,25}}},c={1425,35.5,18.5,71.5}},
    [79202]={i=0,o={{t=0,id=222871,n=6,s="tdb",c={1433,146,25,47}}},c={1433,182,35.5,76}},
    [79203]={i=0,o={{t=0,id=223284,n=1,s="tdb"},{t=0,id=221917,n=1,s="tdb",c={1432,303,46,25}}},c={1436.5,321,53,65}},
    [79204]={i=0,o={{t=0,id=223288,n=1,s="tdb",c={1432,454,60,25}}},c={1436.5,421,60,35}},
    [81886]={i=0,o={{t=0,id=221890,n=1,s="wh"}},c={1432,454,60,25}},
    [81888]={i=0,o={{t=0,id=221890,n=1,s="wh"}},c={1432,454,60,25}},
    [83328]={i=0,o={{t=0,id=222568,n=1,s="tdb",c={1448,-13,13,25}},{t=0,id=222569,n=1,s="tdb",c={1418,-13,13,25}},{t=0,id=222570,n=1,s="tdb",c={1433,23,13,25}}},c={1425,35.5,18.5,71.5}},
  },
}
