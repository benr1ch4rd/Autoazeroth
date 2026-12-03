-- aa/data/world_quests/wq_2536.lua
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
  mapId = 2536,
  q = {
    [91796]={i=286,o={{t=0,id=254911,n=1,s="wh",c={5084,-6252,225.5,234}},{t=0,id=254534,n=1,s="wh",c={5031.5,-6459.5,0,488.5}},{t=0,id=254734,n=1,s="wh"},{t=0,id=255881,n=1,s="wh",c={5052,-6837,239,25}},{t=0,id=255883,n=1,s="wh"}},c={5031.5,-6459.5,128,488.5}},
    [93432]={i=0,o={{t=1,id=259204,n=20,s="wh"},{t=0,id=254847,n=20,s="wh",c={5081,-6524,0,571}},{t=0,id=255741,n=1,s="wh"}},c={5081,-6524,109.5,571}},
    [93433]={i=0,o={{t=0,id=255466,n=1,s="wh",c={5396,-6177,269,25}},{t=0,id=255465,n=1,s="wh",c={4850,-6259,233,25}},{t=0,id=255463,n=1,s="wh",c={4850,-6388,198,25}},{t=0,id=255464,n=1,s="wh",c={5299,-6387,196,25}},{t=0,id=255741,n=1,s="wh"}},c={5123,-6370,232.5,273}},
    [93435]={i=0,o={{t=0,id=255254,n=1,s="wh",c={4707,-6390,185,25}},{t=0,id=255255,n=1,s="wh",c={5204,-6538,183,25}},{t=0,id=255251,n=1,s="wh",c={5253,-6017,220,25}},{t=0,id=254851,n=1,s="wh",c={5121,-5990,201,25}}},c={4980,-6276.5,201.5,286.5}},
    [93436]={i=0,o={{t=0,id=254852,n=3,s="wh",c={5076.5,-6318.5,220,366.5}},{t=0,id=254890,n=7,s="wh",c={5061,-6404.5,0,498.5}},{t=0,id=254853,n=1,s="wh",c={5053,-6898,248,25}},{t=0,id=255601,n=1,s="wh"},{t=0,id=255603,n=1,s="wh"},{t=0,id=255602,n=1,s="wh"}},c={5061,-6404.5,129.5,498.5}},
    [93437]={i=0,o={{t=0,id=254911,n=1,s="wh",c={5083,-6252.5,225.5,233}},{t=0,id=254534,n=1,s="wh",c={5017.5,-6415,0,519}},{t=0,id=254734,n=1,s="wh"},{t=0,id=255881,n=1,s="wh",c={5052,-6830,239,25}},{t=0,id=255883,n=1,s="wh"}},c={5017.5,-6415,128,519}},
    [93440]={i=0,o={{t=0,id=249653,n=1,s="wh"}},c={5052,-6562,219,25}},
  },
}
