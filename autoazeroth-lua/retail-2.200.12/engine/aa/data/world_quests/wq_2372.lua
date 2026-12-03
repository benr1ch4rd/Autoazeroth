-- aa/data/world_quests/wq_2372.lua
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
  mapId = 2372,
  q = {
    [86822]={i=0,o={{t=0,id=240747,n=1,s="wh",c={-884,-3514,71,25}},{t=0,id=246899,n=1,s="wh"},{t=0,id=246863,n=1,s="wh"}},c={-884,-3514,71,25}},
    [86845]={i=0,o={{t=0,id=237511,n=1,s="wh"},{t=0,id=264111,n=1,s="wh"},{t=0,id=248052,n=1,s="wh"},{t=0,id=245207,n=1,s="wh"},{t=0,id=238072,n=1,s="wh"}},c={-1015,-3524,61,25}},
    [86846]={i=0,o={{t=0,id=232033,n=1,s="wh",c={-1016,-3494,62,25}},{t=0,id=245254,n=1,s="wh"},{t=0,id=232031,n=1,s="wh",c={-950,-3532,57,25}},{t=0,id=232036,n=1,s="wh",c={-967,-3563,59,25}},{t=0,id=245305,n=1,s="wh"},{t=0,id=240747,n=1,s="wh"},{t=0,id=232037,n=1,s="wh",c={-881,-3503,72,25}},{t=0,id=232035,n=1,s="wh",c={-916,-3535,70,25}},{t=0,id=251859,n=1,s="wh"}},c={-948.5,-3528.5,64.5,67.5}},
    [89338]={i=0,o={{t=0,id=253978,n=1,s="wh"},{t=1,id=238516,n=4,s="wh",c={-1088.5,-3474,0,195.5}},{t=1,id=238515,n=4,s="wh",c={-1090.5,-3472.5,57.5,198.5}},{t=0,id=251841,n=1,s="wh"}},c={-1088.5,-3472.5,37,200.5}},
    [91000]={i=0,o={{t=2,id=525458,n=25,s="wh"},{t=2,id=525459,n=17,s="wh"},{t=0,id=240579,n=25,s="wh"},{t=0,id=240581,n=34,s="wh"},{t=0,id=245257,n=5,s="wh"},{t=0,id=238101,n=1,s="wh"},{t=0,id=238081,n=1,s="wh",c={-976,-3513,57,25}}},c={-943,-3515.5,35.5,95}},
  },
}
