{ Unit tests of the Quake units, run headless (no window, no OpenGL, no
  sound) by the Build workflow. Every check is counted, the exit code is
  the number of failures. The shareware pak (quake1_demo.pak, with E1M1
  and progs.dat) is read from the directory given as the first argument
  (default ../data/paks). }
program quaketests;

{$mode objfpc}{$H+}

uses
  SysUtils, Classes, Math, Generics.Collections,
  CastleVectors, CastleQuaternions, CastleUriUtils, CastleLog, CastleDownload, CastleFilesUtils,
  CastleKeysMouse, CastleConfig, CastleTransform, CastleGameControllers,
  QuakePak, QuakePalette, QuakeMdl, QuakeGeometry, QuakeRecords, QuakeSprite, CastleScene, X3DNodes, QuakeBsp, QuakePhysics, QuakeProgs, QuakeSaveGame, QuakeDemo, GameInput, GameVideo, GameScreen, QuakeWebSocketRelay, CastleInternalSoundFile,
  QuakeRandomMap, QuakeCaptions, QuakeMapBrowser, GameTranslate, QuakeNet, Sockets, GameFontUi,
  CastleUnicode, ZStream, StrUtils, QuakeEffectInfo, QuakeEffectParticles, QuakeQcGame, GameConsole, GameLogWatch, GameOptions, QuakeModelLight, QuakeLight, QuakeDecals, QuakeBlobShadows, QuakeComplete, CastleImages;

var
  Checks, Failures: Integer;
  CurrentTest: String;

procedure Check(const Cond: Boolean; const Msg: String);
begin
  Inc(Checks);
  if not Cond then
  begin
    Inc(Failures);
    WriteLn('FAIL [', CurrentTest, '] ', Msg);
  end;
end;

procedure CheckEquals(const Expected, Actual: Int64; const Msg: String);
begin
  Check(Expected = Actual, Format('%s: expected %d, got %d', [Msg, Expected, Actual]));
end;

procedure CheckEqualsStr(const Expected, Actual, Msg: String);
begin
  Check(Expected = Actual, Format('%s: expected "%s", got "%s"', [Msg, Expected, Actual]));
end;

procedure CheckNear(const Expected, Actual, Tolerance: Single; const Msg: String);
begin
  Check(Abs(Expected - Actual) <= Tolerance, Format('%s: expected %.3f, got %.3f', [Msg, Expected, Actual]));
end;

procedure CheckVector(const Expected, Actual: TVector3; const Tolerance: Single; const Msg: String);
begin
  Check((Expected - Actual).Length <= Tolerance, Format('%s: expected %s, got %s',
    [Msg, Expected.ToString, Actual.ToString]));
end;

procedure StartTest(const Name: String);
begin
  CurrentTest := Name;
  WriteLn('--- ', Name);
end;

function TempUrl(const Name: String): String;
begin
  Result := FilenameToUriSafe(IncludeTrailingPathDelimiter(GetTempDir) + Name);
end;

{ ---------------------------------------------------------------------- }

procedure TestBspTracer;
var
  Bsp: TQuakeBsp;
  Start: TQuakeEntity;
  Eye, Below: TVector3;
  T: TQuakeTrace;
begin
  StartTest('BSP tracer (e1m1)');
  Bsp := TQuakeBsp.Create;
  try
    Check(Bsp.LoadFromPak('maps/e1m1.bsp'), 'e1m1.bsp loads');
    CheckEqualsStr('e1m1', Bsp.MapName, 'map name');
    Start := Bsp.FindEntity('info_player_start');
    Check(Start <> nil, 'info_player_start exists');
    if Start = nil then
      Exit;
    Eye := Start.Origin + Vector3(0, 0, 22);
    CheckEquals(CONTENTS_EMPTY, Bsp.PointContents(Eye), 'the start is in open space');
    CheckEquals(CONTENTS_SOLID, Bsp.PointContents(Vector3(100000, 0, 0)), 'far outside is solid');
    CheckEquals(CONTENTS_WATER, Bsp.PointContents(Vector3(836, 880, -308)), 'the pool is water');

    { The player hull dropped onto the floor: it stops on a horizontal plane }
    Below := Eye - Vector3(0, 0, 200);
    T := Bsp.TraceHull(1, 0, TVector3.Zero, Eye, Below);
    Check((T.Fraction > 0) and (T.Fraction < 1), Format('floor hit (fraction %.3f)', [T.Fraction]));
    Check(T.PlaneNormal.Z > 0.9, 'floor plane points up');
    Check((T.EndPos.Z < Eye.Z) and (T.EndPos.Z > Below.Z), 'end position between start and target');
    Check(not T.StartSolid and not T.AllSolid, 'start is not in solid');

    { A short move in free space goes the whole way }
    T := Bsp.TraceHull(1, 0, TVector3.Zero, Eye, Eye + Vector3(8, 0, 0));
    CheckNear(1, T.Fraction, 1e-5, 'free move fraction');
    CheckVector(Eye + Vector3(8, 0, 0), T.EndPos, 0.01, 'free move end');

    { A point trace from far outside the map stays in solid }
    T := Bsp.TraceHull(0, 0, TVector3.Zero, Vector3(100000, 0, 0), Vector3(100000, 10, 0));
    Check(T.AllSolid or T.StartSolid, 'outside trace is in solid');
  finally
    Bsp.Free;
  end;
end;

procedure TestPvs;
var
  Bsp: TQuakeBsp;
  Bits: TBytes;
  FatBits: TBytes;
  StartLeaf, FromLeaf, ToLeaf, Mismatches, Seen: Integer;
  InRow: Boolean;
begin
  StartTest('PVS rows (e1m1)');
  Bsp := TQuakeBsp.Create;
  try
    Check(Bsp.LoadFromPak('maps/e1m1.bsp'), 'e1m1.bsp loads');
    Check(Length(Bsp.MarkSurfaces) > Bsp.VisLeafCount, 'marksurfaces loaded');
    StartLeaf := Bsp.PointLeaf(Bsp.FindEntity('info_player_start').Origin + Vector3(0, 0, 22));
    Check(StartLeaf > 0, 'start leaf');
    Check(Bsp.LeafPVS(StartLeaf, Bits), 'start leaf has a PVS row');
    Seen := 0;
    for ToLeaf := 1 to Bsp.VisLeafCount do
      if (Bits[(ToLeaf - 1) div 8] and (1 shl ((ToLeaf - 1) and 7))) <> 0 then
        Inc(Seen);
    Check((Seen > 1) and (Seen < Bsp.VisLeafCount div 2),
      Format('the start sees part of the map (%d of %d leaves)', [Seen, Bsp.VisLeafCount]));
    Check(not Bsp.LeafPVS(0, Bits), 'the solid leaf has no row');

    { The decompressed rows agree with LeafVisible }
    Mismatches := 0;
    FromLeaf := 1;
    while FromLeaf <= Bsp.VisLeafCount do
    begin
      if Bsp.LeafPVS(FromLeaf, Bits) then
        for ToLeaf := 1 to Bsp.VisLeafCount do
        begin
          InRow := (Bits[(ToLeaf - 1) div 8] and (1 shl ((ToLeaf - 1) and 7))) <> 0;
          if InRow <> Bsp.LeafVisible(FromLeaf, ToLeaf) then
            Inc(Mismatches);
        end;
      Inc(FromLeaf, 37);
    end;
    CheckEquals(0, Mismatches, 'LeafPVS matches LeafVisible');

    { The server's fat PVS around the start eye holds the start leaf's row;
      a box at the start is in it, a box outside the map is not }
    Check(Bsp.FatPvs(Bsp.FindEntity('info_player_start').Origin + Vector3(0, 0, 22), FatBits), 'fat PVS at the start');
    Check(Bsp.LeafPVS(StartLeaf, Bits), 'start row again');
    Mismatches := 0;
    for ToLeaf := 1 to Bsp.VisLeafCount do
      if ((Bits[(ToLeaf - 1) div 8] and (1 shl ((ToLeaf - 1) and 7))) <> 0) and
         ((FatBits[(ToLeaf - 1) div 8] and (1 shl ((ToLeaf - 1) and 7))) = 0) then
        Inc(Mismatches);
    CheckEquals(0, Mismatches, 'the fat PVS covers the start leaf''s PVS');
    Check(Bsp.BoxInPvs(Bsp.FindEntity('info_player_start').Origin - Vector3(16, 16, 24),
      Bsp.FindEntity('info_player_start').Origin + Vector3(16, 16, 32), FatBits), 'a box at the start is in the PVS');
    Check(not Bsp.BoxInPvs(Vector3(100000, 0, 0), Vector3(100010, 10, 10), FatBits), 'a box outside the map is not');
  finally
    Bsp.Free;
  end;
end;

procedure TestProgsVm;
var
  Progs: TQuakeProgs;
  Bsp: TQuakeBsp;
  F, Spawned, E, Monsters: Integer;
begin
  StartTest('QuakeC VM (progs.dat)');
  Progs := TQuakeProgs.Create;
  Bsp := TQuakeBsp.Create;
  try
    Check(Progs.Load, 'progs.dat loads');
    if not Progs.Loaded then
      Exit;
    Check(Progs.FunctionIndex('worldspawn') > 0, 'worldspawn function');
    Check(Progs.FieldOfs('origin') >= 0, 'origin field');
    Check(Progs.GlobalOfs('time') >= 0, 'time global');

    { Opcodes through a QuakeC function: anglemod (v - 360 * floor(v / 360))
      uses OP_MUL_F, OP_DIV_F, OP_SUB_F, a builtin call and OP_RETURN }
    F := Progs.FunctionIndex('anglemod');
    Check(F > 0, 'anglemod function');
    if F > 0 then
    begin
      Progs.Global(OFS_PARM0)^.F := 370;
      Progs.Execute(F);
      CheckNear(10, Progs.Global(OFS_RETURN)^.F, 1e-3, 'anglemod(370)');
      Progs.Global(OFS_PARM0)^.F := -10;
      Progs.Execute(F);
      CheckNear(350, Progs.Global(OFS_RETURN)^.F, 1e-3, 'anglemod(-10)');
      Progs.Global(OFS_PARM0)^.F := 45;
      Progs.Execute(F);
      CheckNear(45, Progs.Global(OFS_RETURN)^.F, 1e-3, 'anglemod(45)');
    end;

    { ED_LoadFromFile of E1M1 at skill 1: the known counts of the shareware
      progs; then 10 s of thinks without the player }
    Check(Bsp.LoadFromPak('maps/e1m1.bsp'), 'e1m1.bsp loads');
    Progs.Global(Progs.GTime)^.F := 1.0;
    Spawned := Progs.SpawnEntities(Bsp.Entities, 1);
    CheckEquals(336, Spawned, 'entities spawned');
    CheckEquals(161, Progs.NumEdicts, 'edicts in use');
    CheckEquals(23, Round(Progs.Global(Progs.GTotalMonsters)^.F), 'total_monsters');
    CheckEquals(6, Round(Progs.Global(Progs.GTotalSecrets)^.F), 'total_secrets');
    CheckEquals(96, Progs.PrecachedModels.Count, 'precached models');
    CheckEquals(103, Progs.PrecachedSounds.Count, 'precached sounds');
    for E := 1 to 100 do
      Progs.RunFrame(0.1);
    CheckNear(11, Progs.Global(Progs.GTime)^.F, 0.01, 'time after 10 s');
    Monsters := 0;
    for E := 1 to Progs.NumEdicts - 1 do
      if not Progs.EdictFree(E) and (Pos('monster_', Progs.FieldString(E, Progs.FClassName)) = 1) then
        Inc(Monsters);
    CheckEquals(23, Monsters, 'monsters alive');
    Check(Progs.Statistics.Thinks > 1000, Format('thinks ran (%d)', [Progs.Statistics.Thinks]));
  finally
    Bsp.Free;
    Progs.Free;
  end;
end;

procedure TestProgsExtensions;
var
  Progs: TQuakeProgs;
  E, F, Holder, Tag: Integer;
  Sent: TQuakeAttachSent;
  Changes: TQuakeAttachChanges;
  WOrg, WFwd, WLeft, WUp: TVector3;

  procedure SetS(const N: Integer; const S: String);
  begin
    Progs.Global(OFS_PARM0 + 3 * N)^.I := Progs.NewString(S);
  end;

  procedure SetF(const N: Integer; const F: Single);
  begin
    Progs.Global(OFS_PARM0 + 3 * N)^.F := F;
  end;

  function RetS: String;
  begin
    Result := Progs.GetString(Progs.Global(OFS_RETURN)^.I);
  end;

  function RetF: Single;
  begin
    Result := Progs.Global(OFS_RETURN)^.F;
  end;

begin
  { The DP / FTE builtins of QuakeSpasm-Spiked's extensions, by number }
  StartTest('QuakeC extension builtins');
  Progs := TQuakeProgs.Create;
  try
    if not Progs.Load then
      Exit;
    SetS(0, 'pr_checkextension');
    Check(Progs.CallBuiltin(45, 1) and (RetF = 1), 'cvar("pr_checkextension") is 1');
    SetS(0, 'FRIK_FILE');
    Check(Progs.CallBuiltin(99, 1) and (RetF = 1), 'checkextension FRIK_FILE');
    SetS(0, 'DP_QC_SPRINTF');
    Check(Progs.CallBuiltin(99, 1) and (RetF = 1), 'checkextension DP_QC_SPRINTF');
    SetS(0, 'DP_CSQC_NOTHING');
    Check(Progs.CallBuiltin(99, 1) and (RetF = 0), 'an unknown extension is not supported');
    Check(not Progs.CallBuiltin(301, 2), 'no CSQC builtins (addentities)');

    SetS(0, '12.5abc');
    Progs.CallBuiltin(81, 1);
    CheckNear(12.5, RetF, 1e-4, 'stof');
    SetS(0, 'Health ');
    SetS(1, 'is ');
    SetS(2, '100');
    Progs.CallBuiltin(115, 3);
    CheckEqualsStr('Health is 100', RetS, 'strcat');
    SetS(0, 'arcane');
    SetF(1, 1);
    SetF(2, 3);
    Progs.CallBuiltin(116, 3);
    CheckEqualsStr('rca', RetS, 'substring');
    SetS(0, 'arcane');
    Progs.CallBuiltin(114, 1);
    CheckEquals(6, Round(RetF), 'strlen');
    SetS(0, 'dimensions');
    SetS(1, 'ns');
    SetF(2, 0);
    Progs.CallBuiltin(221, 3);
    CheckEquals(4, Round(RetF), 'strstrofs');
    SetS(0, 'Quake');
    SetF(1, 0);
    Progs.CallBuiltin(222, 2);
    CheckEquals(Ord('Q'), Round(RetF), 'str2chr');
    SetF(0, 2);
    SetF(1, 0);
    SetF(2, 0);
    SetS(3, 'shub');
    Progs.CallBuiltin(224, 4);
    CheckEqualsStr('SHUB', RetS, 'strconv to upper case');
    SetS(0, '%s has %d health, %.2f%%');
    SetS(1, 'Ranger');
    SetF(2, 75);
    SetF(3, 12.345);
    Progs.CallBuiltin(627, 4);
    CheckEqualsStr('Ranger has 75 health, 12.35%', RetS, 'sprintf');
    SetS(0, 'kick "Big Wolf" now');
    Progs.CallBuiltin(441, 1);
    CheckEquals(3, Round(RetF), 'tokenize words');
    SetF(0, 1);
    Progs.CallBuiltin(442, 1);
    CheckEqualsStr('Big Wolf', RetS, 'argv of a quoted word');
    SetS(0, 'a,b;c');
    SetS(1, ',');
    SetS(2, ';');
    Progs.CallBuiltin(479, 3);
    CheckEquals(3, Round(RetF), 'tokenizebyseparator');
    SetS(0, '\skill\2\name\x');
    SetS(1, 'name');
    Progs.CallBuiltin(227, 2);
    CheckEqualsStr('x', RetS, 'infoget');

    SetF(0, 3);
    SetF(1, -1);
    SetF(2, 7);
    Progs.CallBuiltin(94, 3);
    CheckNear(-1, RetF, 1e-6, 'min of three');
    Progs.CallBuiltin(95, 3);
    CheckNear(7, RetF, 1e-6, 'max of three');
    SetF(0, 0);
    SetF(1, 12);
    SetF(2, 10);
    Progs.CallBuiltin(96, 3);
    CheckNear(10, RetF, 1e-6, 'bound');
    SetF(0, 2);
    SetF(1, 10);
    Progs.CallBuiltin(97, 2);
    CheckNear(1024, RetF, 1e-3, 'pow');
    SetF(0, 1);
    SetF(1, 4);
    Progs.CallBuiltin(218, 2);
    CheckEquals(16, Round(RetF), 'bitshift');

    { strzone keeps a string beyond the temporary ring; strunzone frees it }
    SetS(0, 'kept');
    Progs.CallBuiltin(118, 1);
    E := Progs.Global(OFS_RETURN)^.I;
    for F := 1 to 40 do
    begin
      SetF(0, F);
      Progs.CallBuiltin(26, 1);
    end;
    CheckEqualsStr('kept', Progs.GetString(E), 'strzone outlives temporary strings');

    SetS(0, 'qc_test_var');
    SetS(1, '5');
    Check(Progs.CallBuiltin(93, 2) and (RetF = 1), 'registercvar');
    SetS(0, 'qc_test_var');
    Progs.CallBuiltin(45, 1);
    CheckNear(5, RetF, 1e-6, 'cvar of a registered cvar');
    SetS(0, 'qc_test_var');
    Progs.CallBuiltin(448, 1);
    CheckEqualsStr('5', RetS, 'cvar_string');

    { setattachment (DP_GFX_QUAKE3MODELTAGS) }
    SetS(0, 'DP_GFX_QUAKE3MODELTAGS');
    Check(Progs.CallBuiltin(99, 1) and (RetF = 1), 'checkextension DP_GFX_QUAKE3MODELTAGS');
    E := Progs.AllocEdict;
    F := Progs.AllocEdict;
    Check(not Progs.Attachment(E, Holder, Tag), 'a new entity hangs on nothing');
    Progs.Global(OFS_PARM0)^.I := E;
    Progs.Global(OFS_PARM0 + 3)^.I := F;
    SetS(2, 'tag_weapon');
    Check(Progs.CallBuiltin(443, 3), 'setattachment is builtin 443');
    Check(Progs.Attachment(E, Holder, Tag) and (Holder = F) and (Tag = -1),
      'the entity hangs on the other one, on its origin when its model has no such tag');
    Check(not Progs.Attachment(F, Holder, Tag), 'not the other way round');
    Progs.Global(OFS_PARM0)^.I := F;
    SetS(1, 'tag_weapon');
    Check(Progs.CallBuiltin(451, 2) and (RetF = 0), 'gettagindex: 0 for a model without the tag');
    Progs.Global(OFS_PARM0)^.I := E;
    Progs.Global(OFS_PARM0 + 3)^.I := 0;
    SetS(2, '');
    Progs.CallBuiltin(443, 3);
    Check(not Progs.Attachment(E, Holder, Tag), 'the world as the holder lets it go');
    Progs.SetAttachment(E, F, '');
    Check(Progs.Attachment(E, Holder, Tag), 'attached again');
    Progs.FreeEdict(F);
    Check(not Progs.Attachment(E, Holder, Tag), 'a holder that was removed holds nothing');
    Progs.SetAttachment(E, E, '');
    Check(not Progs.Attachment(E, Holder, Tag), 'an entity does not hang on itself');
    { Into a savegame and back }
    F := Progs.AllocEdict;
    Progs.SetAttachment(E, F, '');
    CheckEqualsStr(Format('%d:%d:0', [E, F]), Progs.AttachmentsText, 'the attachments as a savegame''s text');
    CheckEquals(0, Progs.RestoreAttachments(''), 'a savegame without attachments clears them');
    Check(not Progs.Attachment(E, Holder, Tag) and not Progs.HasAttachments, 'nothing is attached then');
    CheckEquals(1, Progs.RestoreAttachments(Format('%d:%d:2 junk 5:5:0 0:3:1', [E, F])),
      'the text restores the attachments it can read');
    Check(Progs.Attachment(E, Holder, Tag) and (Holder = F) and (Tag = 1), 'with the holder and the tag');
    { gettaginfo (DP_QC_GETTAGINFO): the holder at (100, 0, 0) looks along
      Quake's Y; the entity 10 ahead of it (relative) is at (100, 10, 0) }
    SetS(0, 'DP_QC_GETTAGINFO');
    Check(Progs.CallBuiltin(99, 1) and (RetF = 1), 'checkextension DP_QC_GETTAGINFO');
    Progs.Field(F, Progs.FOrigin)^.F := 100;
    Progs.Field(F, Progs.FAngles + 1)^.F := 90;
    Progs.Field(E, Progs.FOrigin)^.F := 10;
    Progs.Global(OFS_PARM0)^.I := F;
    SetF(1, 0);
    Check(Progs.CallBuiltin(452, 2), 'gettaginfo is builtin 452');
    CheckVector(Vector3(100, 0, 0), Progs.GlobalVector(OFS_RETURN), 0.01, 'tag 0 is the entity''s origin');
    Progs.TagWorld(F, 0, WOrg, WFwd, WLeft, WUp);
    CheckVector(Vector3(0, 1, 0), WFwd, 0.01, 'its forward axis follows its angles');
    CheckVector(Vector3(-1, 0, 0), WLeft, 0.01, 'and its left axis');
    Progs.Global(OFS_PARM0)^.I := E;
    SetF(1, 0);
    Progs.CallBuiltin(452, 2);
    CheckVector(Vector3(100, 10, 0), Progs.GlobalVector(OFS_RETURN), 0.01,
      'an attached entity is where its holder puts it');
    { What a demo or the clients are told: the changes since the last time }
    SetLength(Sent, 0);
    Changes := Progs.AttachmentChanges(Sent);
    Check((Length(Changes) = 1) and (Changes[0].E = E) and (Changes[0].Holder = F) and (Changes[0].Tag = 2),
      'a new attachment is a change to tell');
    CheckEquals(0, Length(Progs.AttachmentChanges(Sent)), 'once');
    Progs.SetAttachment(E, 0, '');
    Changes := Progs.AttachmentChanges(Sent);
    Check((Length(Changes) = 1) and (Changes[0].E = E) and (Changes[0].Holder = 0), 'letting go is one too');
    Progs.SetAttachment(E, F, '');
    Progs.AttachmentChanges(Sent);
    Progs.FreeEdict(F);
    Changes := Progs.AttachmentChanges(Sent);
    Check((Length(Changes) = 1) and (Changes[0].Holder = 0), 'and so is the holder being removed');
    Check(Progs.Load and not Progs.HasAttachments, 'loading the progs again forgets them');
  finally
    Progs.Free;
  end;
end;

procedure TestEffectInfo;
const
  Text = '// a comment'#10 +
    'effect TE_TEST'#10 +
    'countabsolute 2'#10 +
    'type static'#10 +
    'color 0xff0000 0x00ff00 // red to green'#10 +
    'size 1 3'#10 +
    'alpha 128 256 64'#10 +
    'tex 8 16'#10 +
    'gravity 0.5'#10 +
    'notunderwater'#10 +
    #10 +
    'effect TE_TEST'#10 +
    'count 3'#10 +
    'type alphastatic'#10 +
    'trailspacing 8'#10 +
    #10 +
    'effect TE_DECAL'#10 +
    'type decal'#10 +
    'effect OTHER'#10 +
    'count 1'#10;
  Text2 = 'effect SPARKS'#10 +
    'countabsolute 8'#10 +
    'type spark'#10 +
    'bounce 1.5'#10 +
    'stretchfactor 2'#10 +
    'gravity 1'#10 +
    'time 10'#10 +
    'alpha 256 256 0'#10 +
    'velocityjitter 20 20 0'#10 +
    'lightradius 200'#10 +
    'lightradiusfade 400'#10 +
    'lightcolor 1 0.5 0.25'#10 +
    'rotate 0 360 -90 90'#10 +
    'effect BLOOD'#10 +
    'countabsolute 5'#10 +
    'type blood'#10 +
    'bounce -1'#10 +
    'gravity 1'#10 +
    'time 10'#10 +
    'alpha 256 256 0'#10 +
    'effect SCORCH'#10 +
    'type decal'#10 +
    'lightradius 100'#10 +
    'lighttime 0.5'#10;
var
  Bsp: TQuakeBsp;
  Light: TVector4;
  I, InSolid: Integer;
  Floor: TQuakeTrace;
  Info: TEffectInfo;
  Fx: TQuakeEffectParticles;
  Sec: PEffectSection;
  Font: TParticleFont;
begin
  { DarkPlaces' effectinfo.txt and the particles it makes }
  StartTest('effectinfo.txt effects');
  Info := TEffectInfo.Create;
  try
    CheckEquals(4, Info.LoadFromText(Text), 'sections with a particle or a decal');
    CheckEquals(3, Info.EffectCount, 'effect names');
    CheckEquals(1, Info.EffectNum('te_test'), 'effect numbers ignore the case');
    CheckEquals(0, Info.EffectNum('TE_MISSING'), 'an unknown effect is 0');
    CheckEquals(2, Info.SectionCount(1), 'two sections of TE_TEST');
    CheckEquals(1, Info.SectionCount(2), 'a decal is a section too');
    Sec := Info.Section(1, 0);
    Check(Sec^.PType = eptStatic, 'type static');
    CheckNear(1, Sec^.Color1.X, 1e-4, 'color 0xff0000');
    CheckNear(1, Sec^.Color2.Y, 1e-4, 'color 0x00ff00');
    CheckNear(0.5, Sec^.AlphaMin, 1e-4, 'alpha 128 is 0.5');
    CheckNear(0.25, Sec^.AlphaFade, 1e-4, 'alpha fade 64 is 0.25 per second');
    CheckEquals(16, Sec^.TexMax, 'tex 8 16');
    Check(Sec^.NotUnderwater, 'notunderwater');
    CheckNear(8, Info.Section(1, 1)^.TrailSpacing, 1e-4, 'trailspacing');
  finally
    Info.Free;
  end;
  Font := TParticleFont.Create;
  try
    Font.LoadFromText('9 0.5 0.25 0.75 0.5'#10);
    CheckNear(0.25, Font.Rect(9).Y, 1e-5, 'particlefont.txt cell');
    CheckNear(0.125, Font.Rect(1).X, 1e-5, 'the default 8 x 8 grid');
  finally
    Font.Free;
  end;
  { Without a scene: count 4 makes 2 absolute + 3 x 4 particles }
  Fx := TQuakeEffectParticles.Create;
  try
    Fx.Info.LoadFromText(Text);
    CheckEquals(14, Fx.Spawn(1, Vector3(0, 0, 0), Vector3(0, 0, 0), 4), 'countabsolute plus count x 4');
    CheckEquals(14, Fx.Count, 'particles alive');
    CheckEquals(0, Fx.Spawn(2, Vector3(0, 0, 0), Vector3(0, 0, 0), 1), 'a decal makes none');
    CheckEquals(10, Fx.Trail(1, Vector3(0, 0, 0), Vector3(64, 0, 0)), 'a 64 unit trail: one every 8 units, 2 absolute');
  finally
    Fx.Free;
  end;
  { Lights, bounces and sparks: the keys of the second text }
  Info := TEffectInfo.Create;
  try
    CheckEquals(3, Info.LoadFromText(Text2), 'a section that only makes a light is kept');
    Sec := Info.Section(1, 0);
    Check((Sec^.PType = eptSpark) and (Sec^.Bounce = 1.5) and (Sec^.StretchFactor = 2), 'bounce and stretchfactor');
    Check((Sec^.LightRadius = 200) and (Sec^.LightRadiusFade = 400) and (Sec^.LightColor.Y = 0.5),
      'lightradius, lightradiusfade and lightcolor');
    Check((Sec^.RotateMax = 360) and (Sec^.SpinMin = -90) and (Sec^.SpinMax = 90), 'rotate');
    Check((Info.Section(3, 0)^.PType = eptDecal) and (Info.Section(3, 0)^.LightTime = 0.5), 'lighttime of a decal''s light');
  finally
    Info.Free;
  end;
  Bsp := TQuakeBsp.Create;
  Fx := TQuakeEffectParticles.Create;
  try
    Check(Bsp.LoadFromPak('maps/e1m1.bsp'), 'e1m1.bsp loads');
    Fx.Info.LoadFromText(Text2);
    Fx.WorldBsp := Bsp;
    Lighting.Clear;
    { Sparks dropped over the floor of E1M1's start bounce and stay above it }
    CheckEquals(8, Fx.Spawn(1, Vector3(480, 352, 60), Vector3(0, 0, 0), 1), 'eight sparks');
    CheckEquals(1, Fx.Lights, 'and the effect''s light');
    Light := TVector4.Zero;
    for I := 0 to MaxDLights - 1 do
      if Lighting.DLightUniform(I).W = 200 then
        Light := Lighting.DLightUniform(I);
    Check((Light.W = 200) and (Abs(Light.Y - 60) < 0.01), Format('a dynamic light of radius 200 at the effect (%.0f)',
      [Light.W]));
    { lightcolor 1 0.5 0.25: the light's color, white with the switch off }
    for I := 0 to MaxDLights - 1 do
      if Lighting.DLightUniform(I).W = 200 then
      begin
        Check(TVector3.Equals(Lighting.DLightColor(I), Vector3(1, 0.5, 0.25)), 'the light has the effect''s color');
        DLightColors := False;
        Check(TVector3.Equals(Lighting.DLightColor(I), Vector3(1, 1, 1)), 'white with r_coloreddlights 0');
        DLightColors := True;
      end;
    CheckEquals(1, Lighting.DLightsColored, 'one colored light counted');
    { An explosion is orange, lightning blue, a shot white }
    Lighting.Clear;
    Lighting.TriggerMuzzleFlash(Vector3(0, 0, 0), 6.0);
    Check(TVector3.Equals(Lighting.DLightColor(0), DLightExplosion), 'an explosion''s light is orange');
    Lighting.TriggerMuzzleFlash(Vector3(0, 0, 0), 3.0, DLightLightning);
    Check(Lighting.DLightColor(1).Z > Lighting.DLightColor(1).X, 'lightning''s is blue');
    Lighting.TriggerMuzzleFlash(Vector3(0, 0, 0), 2.0);
    Check(TVector3.Equals(Lighting.DLightColor(2), DLightWhite), 'a shot''s is white');
    Lighting.Clear;
    for I := 1 to 150 do
      Fx.Update(0.02, Vector3(1, 0, 0), Vector3(0, 1, 0));
    Check((Fx.Count = 8) and (Fx.Bounces >= 8), Format('they hit the floor (%d hits) and are still there', [Fx.Bounces]));
    { Blood (bounce -1) is gone when it lands }
    CheckEquals(5, Fx.Spawn(2, Vector3(480, 352, 60), Vector3(0, 0, 0), 1), 'five drops of blood');
    for I := 1 to 150 do
      Fx.Update(0.02, Vector3(1, 0, 0), Vector3(0, 1, 0));
    CheckEquals(8, Fx.Count, 'which the floor takes');
    CheckEquals(0, Fx.Spawn(3, Vector3(480, 352, 60), Vector3(0, 0, 0), 1), 'a decal makes no particle');
    CheckEquals(2, Fx.Lights, 'but its light');
    { An impact's effect half a unit inside the floor, its particles
      jittered 24 units around: none starts in the solid }
    Fx.Clear;
    Fx.Info.Clear;
    Fx.WorldBsp := Bsp;
    Fx.Info.LoadFromText('effect wallpuff' + LineEnding + 'count 40' + LineEnding + 'type smoke' + LineEnding +
      'originjitter 24 24 24' + LineEnding + 'time 5 5' + LineEnding + 'size 2 2' + LineEnding +
      'alpha 256 256 0' + LineEnding);
    Floor := Bsp.TraceHull(0, 0, TVector3.Zero, Vector3(480, 352, 60), Vector3(480, 352, -200));
    Check((Floor.Fraction < 1) and (Bsp.PointContents(Floor.EndPos - Vector3(0, 0, 0.5)) = -2),
      'half a unit under the floor is solid');
    CheckEquals(40, Fx.Spawn(1, Floor.EndPos - Vector3(0, 0, 0.5), Vector3(0, 0, 0), 1), 'forty puffs of smoke');
    InSolid := 0;
    for I := 0 to Fx.Count - 1 do
      if Bsp.PointContents(Fx.ParticleOrigin(I)) = -2 then
        Inc(InSolid);
    Check((InSolid = 0) and (Fx.KeptOut > 5), Format('none starts inside the floor (%d in solid, %d kept out)',
      [InSolid, Fx.KeptOut]));
  finally
    Fx.Free;
    Bsp.Free;
    Lighting.Clear;
  end;
end;

procedure TestSkinContents;
var
  Game: TQuakeQcGame;
  E, Door, FSkin, X, Y, Z: Integer;
  Inside, Gap, P, Org: TVector3;
  HaveInside, HaveGap: Boolean;
  Model: String;
begin
  { FTE_ENT_SKIN_CONTENTS: a brush entity with skin -3 is water inside its
    model's brushes, and only there }
  StartTest('Brush entity contents (FTE_ENT_SKIN_CONTENTS)');
  Game := TQuakeQcGame.Create;
  try
    if not Game.LoadLevel('e1m1', 1, False) then
    begin
      Check(False, 'e1m1 loads in QuakeC mode');
      Exit;
    end;
    FSkin := Game.Progs.FieldOfs('skin');
    Door := 0;
    for E := 1 to Game.Progs.NumEdicts - 1 do
      if not Game.Progs.EdictFree(E) and (Game.Progs.FieldString(E, Game.Progs.FModel) = '*1') then
      begin
        Door := E;
        Break;
      end;
    Check(Door > 0, 'the entity of brush model 1');
    if Door = 0 then
      Exit;
    { A point in its brushes and one in a gap of its box, where the world is empty }
    Org := Game.Progs.FieldVector(Door, Game.Progs.FOrigin);
    HaveInside := False;
    HaveGap := False;
    for X := 1 to 7 do
      for Y := 1 to 7 do
        for Z := 1 to 7 do
        begin
          P := Game.Bsp.Models[1].Mins + (Game.Bsp.Models[1].Maxs - Game.Bsp.Models[1].Mins) * Vector3(X / 8, Y / 8, Z / 8);
          if Game.Bsp.PointContents(P + Org) <> CONTENTS_EMPTY then
            Continue;
          if Game.Bsp.HullPointContents(0, Game.Bsp.Models[1].HeadNodes[0], P) <> CONTENTS_EMPTY then
          begin
            Inside := P + Org;
            HaveInside := True;
          end else
          begin
            Gap := P + Org;
            HaveGap := True;
          end;
        end;
    Check(HaveInside, 'a point in its brushes');
    if not HaveInside then
      Exit;
    Model := Game.Progs.FieldString(Door, Game.Progs.FClassName);
    CheckEquals(CONTENTS_EMPTY, Game.PointContents(Game.Progs, Inside), Format('a %s is no liquid', [Model]));
    Game.Progs.Field(Door, FSkin)^.F := CONTENTS_WATER;
    Game.FindContentsEntities;
    CheckEquals(CONTENTS_WATER, Game.PointContents(Game.Progs, Inside), 'skin -3 makes it water in its brushes');
    if HaveGap then
      CheckEquals(CONTENTS_EMPTY, Game.PointContents(Game.Progs, Gap), 'and not in a gap of its box');
    Game.Progs.Field(Door, FSkin)^.F := CONTENTS_LAVA;
    CheckEquals(CONTENTS_LAVA, Game.PointContents(Game.Progs, Inside), 'skin -5 makes it lava');
    { The player with the feet in it is in the liquid }
    CheckEquals(0, Game.PlayerWaterLevel(1), 'the player starts dry');
    Game.Phys.Teleport(Inside + Vector3(0, 0, 23));
    Game.Progs.SetFieldVector(1, Game.Progs.FOrigin, Game.Phys.Origin);
    Game.Frame(Default(TQuakeUserCmd), 0, 0, 0.05, False, 0);
    Check(Game.PlayerWaterLevel(1) > 0, Format('the player in it has a water level (%d)', [Game.PlayerWaterLevel(1)]));
  finally
    Game.Free;
  end;
end;

procedure TestLightStyleLerp;
var
  L: TQuakeLighting;
  Was: Boolean;
begin
  Was := LightStyleLerp;
  L := TQuakeLighting.Create;
  try
    { 'a' is 0, 'e' a third of normal light: a step small enough to blend }
    L.SetStyle(40, 'ae');
    { 'a' to 'z': a strobe, which stays abrupt }
    L.SetStyle(41, 'az');
    LightStyleLerp := True;
    CheckNear(0, L.GetStyleMultiplier(40), 1e-4, 'the first step at its start');
    L.Update(0.055, TVector3.Zero);
    CheckNear(1 / 6, L.GetStyleMultiplier(40), 1e-4, 'half way to the next step (in quarters)');
    CheckNear(0, L.GetStyleMultiplier(41), 1e-4, 'a strobe is not blended');
    LightStyleLerp := False;
    CheckNear(0, L.GetStyleMultiplier(40), 1e-4, 'r_lerplightstyles 0: the step as it is');
    LightStyleLerp := True;
    L.Update(0.05, TVector3.Zero);
    CheckNear(1 / 3, L.GetStyleMultiplier(40), 1e-4, 'the next step after a tenth of a second');
    CheckNear(2 + 1 / 12, L.GetStyleMultiplier(41), 1e-4, 'the strobe on');
    Check(L.BlendedStyles >= 2, Format('the standard patterns have steps to blend (%d styles)', [L.BlendedStyles]));
  finally
    L.Free;
    LightStyleLerp := Was;
  end;
end;

procedure TestModelLight;
var
  Bsp: TQuakeBsp;
  One, Two, Zero: array[0..63] of Single;
  I, Lit, FW, FH: Integer;
  A, B, C, Tint: TVector3;
begin
  { R_LightPoint: the lightmap under a model }
  StartTest('Light of the world on models');
  for I := 0 to 63 do
  begin
    One[I] := 1;
    Two[I] := 2;
    Zero[I] := 0;
  end;
  Bsp := TQuakeBsp.Create;
  try
    Check(Bsp.LoadFromPak('maps/e1m1.bsp'), 'e1m1.bsp loads');
    { The player's start of E1M1 }
    Check(Bsp.LightPoint(Vector3(480, 352, 46), One, A) and (A.X > 0) and (A.X <= 4 * 255),
      Format('the floor under the start gives its light (%.0f)', [A.X]));
    Check((A.X = A.Y) and (A.Y = A.Z), 'gray without a .lit file');
    Check(Bsp.LightPoint(Vector3(480, 352, 46), Two, B) and (Abs(B.X - 2 * A.X) < 0.01),
      'the lightstyles scale it');
    Check(Bsp.LightPoint(Vector3(480, 352, 46), Zero, C) and (C.X = 0), 'down to the dark');
    Check(Bsp.LightPoint(Vector3(480, 352, 46), [], C) and (C.X = A.X), 'no styles means their normal value');
    Check(Bsp.LightPoint(Vector3(480, 352, 60), One, C) and (C.X = A.X),
      'a point a little higher above the same floor takes the same light');
    Check(not Bsp.LightPoint(Vector3(480, 352, -6000), One, C) and (C.X = 0), 'nothing below the map');
    { The lightmap sizes of the faces (the atlas pages of brush entities
      are sized by them) }
    Lit := 0;
    for I := Bsp.Models[1].FirstFace to Bsp.Models[1].FirstFace + Bsp.Models[1].NumFaces - 1 do
      if Bsp.FaceLightmapSize(I, FW, FH) and (FW >= 1) and (FW <= 256) and (FH >= 1) and (FH <= 256) then
        Inc(Lit);
    Check(Lit > 0, Format('the faces of a brush entity have lightmap sizes (%d faces)', [Lit]));
    Check(not Bsp.FaceLightmapSize(-1, FW, FH) and not Bsp.FaceLightmapSize(MaxInt, FW, FH), 'not a face out of range');
    Tint := ModelLightAt(Bsp, Vector3(480, 352, 46));
    Check((Tint.X >= ModelLightMin) and (Tint.X <= ModelLightMax) and
      (Abs(Tint.X - EnsureRange(A.X / 128, ModelLightMin, ModelLightMax)) < 0.01),
      Format('a model there is tinted by it (%.2f)', [Tint.X]));
    Tint := ModelLightAt(nil, Vector3(0, 0, 0));
    Check(Abs(Tint.X - 1) < 0.01, 'without a map a model keeps its own brightness');
    Check(ModelIsFullBright('progs/flame2.mdl') and ModelIsFullBright('progs/bolt3.mdl') and
      not ModelIsFullBright('progs/soldier.mdl'), 'flames and lightning stay full bright');
  finally
    Bsp.Free;
  end;
end;

procedure TestDecals;
var
  Bsp: TQuakeBsp;
  D: TQuakeDecals;
  I: Integer;
  Floor, Door: TVector3;
begin
  { Marks of shots, explosions and blood on the level }
  StartTest('Decals on the level');
  Bsp := TQuakeBsp.Create;
  D := TQuakeDecals.Create;
  try
    Check(Bsp.LoadFromPak('maps/e1m1.bsp'), 'e1m1.bsp loads');
    { A point 4 units over the floor of E1M1's start (CGE coordinates) }
    Floor := Bsp.TraceHull(0, 0, TVector3.Zero, Vector3(480, 352, 46), Vector3(480, 352, -500)).EndPos;
    Floor := Vector3(Floor.X, Floor.Z + 4, -Floor.Y);
    Check(not D.Add(dkBullet, Floor), 'no level, no decal');
    D.WorldBsp := Bsp;
    Check(D.Add(dkBullet, Floor) and (D.Count = 1), 'a shot leaves a mark on the floor next to it');
    Check(not D.Add(dkBullet, Floor + Vector3(0, 40, 0)), 'not from the middle of the room');
    Check(D.Add(dkScorch, Floor + Vector3(0, 20, 0)) and (D.Count = 2), 'an explosion reaches further');
    Check(D.Add(dkBlood, Floor), 'blood');
    DecalsEnabled := False;
    Check(not D.Add(dkBullet, Floor), 'r_decals 0 makes none');
    DecalsEnabled := True;
    for I := 1 to MaxDecals + 10 do
      D.Add(dkBullet, Floor);
    Check((D.Count = MaxDecals) and (D.Made = MaxDecals + 13), Format('the oldest go when there are %d', [MaxDecals]));
    D.Update(DecalLife - 1);
    Check(D.Count = MaxDecals, 'they stay for a while');
    D.Update(1.5);
    Check(D.Count = 0, 'and are gone after it');
    { A leaf of E1M1's first door (model 2): its east face is at x 255 }
    Door := Bsp.TraceHull(0, 2, TVector3.Zero, Vector3(340, 576, 40), Vector3(100, 576, 40)).EndPos;
    Check(Abs(Door.X - 255) < 8, Format('the door''s face is found (x %.0f)', [Door.X]));
    Door := Vector3(Door.X + 2, Door.Z, -Door.Y);
    Check(not D.Add(dkBullet, Door), 'a door the view did not list takes no mark');
    D.BeginMovers;
    D.AddMover(2, TVector3.Zero);
    Check(D.Add(dkBullet, Door) and (D.Count = 1) and (D.MadeOnMovers = 1), 'a shot leaves a mark on a door');
    D.Update(0.1);
    Check((D.Count = 1) and (D.Moved = 0), 'which stays while the door does');
    D.BeginMovers;
    D.AddMover(2, Vector3(0, 0, -50));
    D.Update(0.1);
    Check((D.Count = 1) and (D.Moved = 1), 'and goes along when the door opens');
    D.Update(0.1);
    Check(D.Count = 1, 'a frame without a list (a pause) keeps it');
    D.BeginMovers;
    D.Update(0.1);
    Check(D.Count = 0, 'it goes with a door that is not there any more');
    { Blob shadows ask the decals for the floor under a model }
    Decals.WorldBsp := Bsp;
    BlobShadows.BeginFrame;
    Check(BlobShadows.Add(Vector3(480, -352, 88), 16), 'a shadow under a model standing at E1M1''s start');
    Check(not BlobShadows.Add(Vector3(480, -352, 88 + 300), 16), 'none under one high in the air');
    BlobShadowsEnabled := False;
    Check(not BlobShadows.Add(Vector3(480, -352, 88), 16), 'none with r_shadows 0');
    BlobShadowsEnabled := True;
    BlobShadows.EndFrame;
    Check((BlobShadows.Count = 1) and (BlobShadows.Models = 3), 'one shadow of three models counted');
    Decals.WorldBsp := nil;
    D.Add(dkBullet, Floor);
    D.Clear;
    Check((D.Count = 0) and (D.WorldBsp = nil), 'a level change clears them');
  finally
    D.Free;
    Bsp.Free;
  end;
end;

procedure TestModelGlow;
var
  Mdl: TQuakeMdl;
  Stream: TMemoryStream;
  Glow: TCastleImage;
  Scene: TCastleScene;
  X, Y, Opaque: Integer;
begin
  { The soldier's skin has pixels of the palette's fullbright range: they
    become an image of their own, and a second shape of the scene }
  Stream := Pak.GetStream('progs/soldier.mdl');
  Mdl := TQuakeMdl.Create('glowtest');
  try
    Check((Stream <> nil) and Mdl.LoadFromStream(Stream), 'soldier.mdl loads');
    Check(Mdl.GlowSkinId(0) <> '', 'its skin has fullbright pixels');
    CheckEqualsStr(Mdl.GlowSkinId(0), Mdl.GlowSkinId(0), 'the image is made once');
    Glow := Palette.GetCachedImage(Mdl.GlowSkinId(0));
    Check(Glow is TRGBAlphaImage, 'an image with alpha');
    Opaque := 0;
    if Glow is TRGBAlphaImage then
      for Y := 0 to Glow.Height - 1 do
        for X := 0 to Glow.Width - 1 do
          if TRGBAlphaImage(Glow).PixelPtr(X, Y)^.W > 0 then
            Inc(Opaque);
    Check((Opaque > 100) and (Opaque < Glow.Width * Glow.Height div 2),
      Format('only the fullbright pixels are in it (%d of %d)', [Opaque, Glow.Width * Glow.Height]));
    CheckEqualsStr('', Mdl.GlowSkinId(7), 'no image for a skin the model does not have');
    Scene := Mdl.CreateScene(0);
    try
      CheckEquals(2, Scene.Shapes.ShapesCount(False), 'the scene draws the model and its fullbright pixels');
    finally
      Scene.Free;
    end;
  finally
    Mdl.Free;
    Stream.Free;
  end;
end;

procedure TestClusterSize;
begin
  { The most faces of a PVS cluster by the size of the map }
  StartTest('Cluster size');
  ClusterFacesWanted := 0;
  CheckEquals(256, ClusterFacesFor(8000), 'a map of the game keeps clusters of 256 faces');
  CheckEquals(256, ClusterFacesFor(32768), 'up to 32 768 faces');
  CheckEquals(512, ClusterFacesFor(65536), 'twice as many on a map twice that size');
  CheckEquals(1024, ClusterFacesFor(171508), 'and 1024 on a huge one (ad_tears)');
  CheckEquals(1024, ClusterFacesFor(2000000), 'never more');
  ClusterFacesWanted := 400;
  CheckEquals(400, ClusterFacesFor(8000), 'r_clusterfaces sets it for every map');
  ClusterFacesWanted := 2;
  CheckEquals(16, ClusterFacesFor(8000), 'at least 16');
  ClusterFacesWanted := 0;
end;

procedure TestMd3;
var
  S: TMemoryStream;
  Mdl: TQuakeMdl;
  SurfaceStart, I: Integer;
  TagOrigin, AttPos: TVector3;
  TagRot: TQuaternion;
  AttRot: TVector4;

  procedure Int(const V: LongInt);
  begin
    S.WriteBuffer(V, 4);
  end;

  procedure Flt(const V: Single);
  begin
    S.WriteBuffer(V, 4);
  end;

  procedure Shrt(const V: SmallInt);
  begin
    S.WriteBuffer(V, 2);
  end;

  procedure Txt(const T: String; const Size: Integer);
  var
    Buf: array[0..63] of Byte;
  begin
    FillChar(Buf, SizeOf(Buf), 0);
    if T <> '' then
      Move(T[1], Buf, Min(Length(T), Size));
    S.WriteBuffer(Buf, Size);
  end;

begin
  { Quake III's MD3 through the Alias model loader: one triangle, two frames }
  StartTest('MD3 models');
  S := TMemoryStream.Create;
  Mdl := TQuakeMdl.Create('md3test');
  try
    Txt('IDP3', 4); Int(15); Txt('test', 64);
    Int(0); Int(2); Int(1); Int(1); Int(0);           { flags, frames, tags, surfaces, skins }
    Int(108); Int(108 + 112); Int(108 + 112 + 224); Int(0);  { the frames, tags, surfaces, end }
    for I := 0 to 1 do
    begin
      Flt(-8); Flt(-8); Flt(-8); Flt(8); Flt(8); Flt(8); Flt(0); Flt(0); Flt(0); Flt(12);
      Txt('pose' + IntToStr(I), 16);
    end;
    { One tag: in the first frame 20 ahead and 40 up, as the model stands;
      in the second 8 higher and turned a quarter to the left (its
      forward is Quake's Y, its left Quake's -X) }
    Txt('tag_Weapon', 64);
    Flt(20); Flt(0); Flt(40);
    Flt(1); Flt(0); Flt(0); Flt(0); Flt(1); Flt(0); Flt(0); Flt(0); Flt(1);
    Txt('tag_Weapon', 64);
    Flt(20); Flt(0); Flt(48);
    Flt(0); Flt(1); Flt(0); Flt(-1); Flt(0); Flt(0); Flt(0); Flt(0); Flt(1);
    SurfaceStart := S.Position;
    Txt('IDP3', 4); Txt('surface', 64);
    Int(0); Int(2); Int(1); Int(3); Int(1);            { flags, frames, shaders, vertices, triangles }
    Int(108); Int(108 + 12); Int(108 + 12 + 68); Int(108 + 12 + 68 + 24); Int(108 + 12 + 68 + 24 + 48);
    Int(0); Int(1); Int(2);                            { the triangle }
    Txt('textures/none', 64); Int(0);                  { its shader }
    Flt(0); Flt(1); Flt(1); Flt(1); Flt(0.5); Flt(0);  { texture coordinates }
    for I := 0 to 1 do
    begin
      Shrt(-8 * 64); Shrt(0); Shrt(I * 16 * 64); Shrt(0);
      Shrt(8 * 64); Shrt(0); Shrt(I * 16 * 64); Shrt(0);
      Shrt(0); Shrt(0); Shrt((8 + I * 16) * 64); Shrt(0);
    end;
    Check(S.Position - SurfaceStart = 108 + 12 + 68 + 24 + 48, 'the test surface has its size');
    S.Position := 0;
    Check(Mdl.LoadFromStream(S), 'an MD3 loads by its first bytes');
    CheckEquals(2, Mdl.FrameCount, 'its frames');
    CheckEquals(1, Mdl.SkinCount, 'one skin of all its textures');
    CheckEqualsStr('pose1', Mdl.Frames[1].Name, 'the frames'' names');
    CheckEquals(3, Mdl.Frames[0].Coords.Count, 'three vertices');
    { Quake (0, 0, 8) is CGE (0, 8, 0); the second frame is 16 units up }
    CheckVector(Vector3(0, 8, 0), Mdl.Frames[0].Coords[2], 0.01, 'a vertex of the first frame');
    CheckVector(Vector3(0, 24, 0), Mdl.Frames[1].Coords[2], 0.01, 'and of the second');
    Check(Mdl.FindFrame('pose') = 0, 'frames are found by name');
    { Its tag, a place for every frame }
    CheckEquals(1, Mdl.TagCount, 'one tag');
    CheckEquals(0, Mdl.TagIndex('TAG_weapon'), 'found by its name, whatever the case');
    CheckEquals(-1, Mdl.TagIndex('tag_head'), 'and not another one');
    Check(Mdl.TagPlace(0, 0, TagOrigin, TagRot), 'the tag has a place');
    CheckVector(Vector3(20, 40, 0), TagOrigin, 0.01, 'Quake (20, 0, 40) is CGE (20, 40, 0)');
    CheckVector(Vector3(5, 0, 0), TagRot.Rotate(Vector3(5, 0, 0)), 0.01, 'not turned in the first frame');
    Mdl.TagPlace(1, 0, TagOrigin, TagRot);
    CheckVector(Vector3(20, 48, 0), TagOrigin, 0.01, 'higher in the second frame');
    { forward (CGE X) becomes Quake's Y, which is CGE's -Z }
    CheckVector(Vector3(0, 0, -5), TagRot.Rotate(Vector3(5, 0, 0)), 0.01, 'and turned a quarter to the left');
    CheckVector(Vector3(0, 5, 0), TagRot.Rotate(Vector3(0, 5, 0)), 0.01, 'about the height');
    Check(not Mdl.TagPlace(0, 3, TagOrigin, TagRot), 'a tag the model does not have has no place');
    Mdl.TagPlace(1, 0, TagOrigin, TagRot);
    { An entity on the tag (setattachment): the holder at (100, 0, 0)
      turned a quarter to the left itself, the entity 10 ahead of the tag.
      The tag is then at 100 + (0, 48, -20); the entity's 10 ahead,
      turned twice, point back along X. }
    ComposeAttachment(Vector3(100, 0, 0), Vector4(0, 1, 0, Pi / 2), TagOrigin, TagRot,
      Vector3(10, 0, 0), Vector4(0, 1, 0, 0), AttPos, AttRot);
    CheckVector(Vector3(90, 48, -20), AttPos, 0.01, 'an attached entity''s place: the holder, the tag, its own');
    CheckNear(Pi, Abs(AttRot.W), 0.01, 'and its turn is the sum of the holder''s and the tag''s');
    CheckNear(1, Abs(AttRot.Y), 0.01, 'about the height');
    { Without a tag it stays on the holder's origin }
    ComposeAttachment(Vector3(100, 0, 0), Vector4(0, 1, 0, 0), TVector3.Zero, TQuaternion.ZeroRotation,
      Vector3(0, 7, 0), Vector4(0, 1, 0, 0), AttPos, AttRot);
    CheckVector(Vector3(100, 7, 0), AttPos, 0.01, 'on the holder''s origin without a tag');
    { A file cut short does not load (and does not read past its end) }
    S.Size := SurfaceStart + 150;
    S.Position := 0;
    Mdl.Free;
    Mdl := TQuakeMdl.Create('md3cut');
    Check(not Mdl.LoadFromStream(S), 'an MD3 cut short is refused');
  finally
    Mdl.Free;
    S.Free;
  end;
end;

procedure TestIqm;
var
  TagOrigin, AxF, AxL, AxU: TVector3;
  TagRot: TQuaternion;
  TagNum: Integer;
  S: TMemoryStream;
  Mdl: TQuakeMdl;
  Hdr: array[0..26] of LongInt;
  OfsText, OfsMeshes, OfsArrays, OfsPos, OfsTex, OfsIdx, OfsWgt, OfsTris, OfsJoints, OfsPoses, OfsAnims, OfsFrames,
    I: Integer;
  Magic: array[0..15] of AnsiChar = 'INTERQUAKEMODEL';
  B: Byte;
  W: Word;

  procedure Int(const V: LongInt);
  begin
    S.WriteBuffer(V, 4);
  end;

  procedure Flt(const V: Single);
  begin
    S.WriteBuffer(V, 4);
  end;

  procedure Bytes4(const A, B1, C, D: Byte);
  begin
    B := A; S.WriteBuffer(B, 1);
    B := B1; S.WriteBuffer(B, 1);
    B := C; S.WriteBuffer(B, 1);
    B := D; S.WriteBuffer(B, 1);
  end;

  { A joint or a pose's fixed part: no rotation, scale 1 }
  procedure Still(const X, Y, Z: Single);
  begin
    Flt(X); Flt(Y); Flt(Z);
    Flt(0); Flt(0); Flt(0); Flt(1);
    Flt(1); Flt(1); Flt(1);
  end;

begin
  { An IQM skinned at load: two joints, the second lifted 8 units and
    turned a quarter around the up axis in the second frame }
  StartTest('IQM models');
  S := TMemoryStream.Create;
  Mdl := TQuakeMdl.Create('iqmtest');
  try
    S.WriteBuffer(Magic, 16);
    FillChar(Hdr, SizeOf(Hdr), 0);
    S.WriteBuffer(Hdr, SizeOf(Hdr));
    OfsText := S.Position;
    { 0 "", 1 root, 6 top, 10 wave, 15 none }
    B := 0; S.WriteBuffer(B, 1);
    S.WriteBuffer(PAnsiChar('root')^, 5);
    S.WriteBuffer(PAnsiChar('top')^, 4);
    S.WriteBuffer(PAnsiChar('wave')^, 5);
    S.WriteBuffer(PAnsiChar('none')^, 5);
    OfsMeshes := S.Position;
    Int(0); Int(15); Int(0); Int(4); Int(0); Int(1);
    OfsArrays := S.Position;
    for I := 0 to 3 do
    begin
      Int(0); Int(0); Int(0); Int(0); Int(0);
    end;
    OfsPos := S.Position;
    Flt(0); Flt(0); Flt(0);       { held by the root }
    Flt(4); Flt(0); Flt(16);      { held by the top joint }
    Flt(0); Flt(0); Flt(8);       { half by each }
    Flt(1); Flt(1); Flt(1);       { held by nothing }
    OfsTex := S.Position;
    for I := 0 to 3 do
    begin
      Flt(0.5); Flt(0.5);
    end;
    OfsIdx := S.Position;
    Bytes4(0, 0, 0, 0); Bytes4(1, 0, 0, 0); Bytes4(0, 1, 0, 0); Bytes4(0, 0, 0, 0);
    OfsWgt := S.Position;
    Bytes4(255, 0, 0, 0); Bytes4(255, 0, 0, 0); Bytes4(128, 128, 0, 0); Bytes4(0, 0, 0, 0);
    OfsTris := S.Position;
    Int(0); Int(1); Int(2);
    OfsJoints := S.Position;
    Int(1); Int(-1); Still(0, 0, 0);
    Int(6); Int(0); Still(0, 0, 16);
    OfsPoses := S.Position;
    Int(-1); Int(0); Still(0, 0, 0);
    for I := 0 to 9 do
      Flt(0);
    { The top joint: its height (channel 2) and its turn (the quaternion's
      z and w, channels 5 and 6) follow the frames }
    Int(0); Int((1 shl 2) or (1 shl 5) or (1 shl 6)); Still(0, 0, 16);
    Flt(0); Flt(0); Flt(8 / 65535);
    Flt(0); Flt(0); Flt(Sqrt(0.5) / 65535); Flt((Sqrt(0.5) - 1) / 65535);
    Flt(0); Flt(0); Flt(0);
    OfsAnims := S.Position;
    Int(10); Int(0); Int(2); Flt(10); Int(0);
    OfsFrames := S.Position;
    for I := 0 to 2 do
    begin
      W := 0; S.WriteBuffer(W, 2);
    end;
    for I := 0 to 2 do
    begin
      W := 65535; S.WriteBuffer(W, 2);
    end;
    { The vertex arrays and the header, now that the offsets are known }
    S.Position := OfsArrays;
    Int(0); Int(0); Int(7); Int(3); Int(OfsPos);
    Int(1); Int(0); Int(7); Int(2); Int(OfsTex);
    Int(4); Int(0); Int(1); Int(4); Int(OfsIdx);
    Int(5); Int(0); Int(1); Int(4); Int(OfsWgt);
    Hdr[0] := 2; Hdr[1] := S.Size;
    Hdr[3] := OfsMeshes - OfsText; Hdr[4] := OfsText;
    Hdr[5] := 1; Hdr[6] := OfsMeshes;
    Hdr[7] := 4; Hdr[8] := 4; Hdr[9] := OfsArrays;
    Hdr[10] := 1; Hdr[11] := OfsTris;
    Hdr[13] := 2; Hdr[14] := OfsJoints;
    Hdr[15] := 2; Hdr[16] := OfsPoses;
    Hdr[17] := 1; Hdr[18] := OfsAnims;
    Hdr[19] := 2; Hdr[20] := 3; Hdr[21] := OfsFrames;
    S.Position := 16;
    S.WriteBuffer(Hdr, SizeOf(Hdr));
    S.Position := 0;
    Check(Mdl.LoadFromStream(S), 'an IQM loads by its first bytes');
    CheckEquals(2, Mdl.FrameCount, 'a frame of positions for each frame of the animation');
    CheckEqualsStr('wave2', Mdl.Frames[1].Name, 'named after the animation');
    CheckEquals(4, Mdl.Frames[0].Coords.Count, 'four vertices');
    { Quake (x, y, z) is CGE (x, z, -y). The first frame is the model as made. }
    CheckVector(Vector3(4, 16, 0), Mdl.Frames[0].Coords[1], 0.01, 'the first frame is the pose it was made in');
    CheckVector(Vector3(0, 8, 0), Mdl.Frames[0].Coords[2], 0.01, 'for every vertex');
    { The second: the top joint is 8 higher and a quarter turned, so its
      vertex, 4 units along x from it, is 4 along y and 8 higher }
    CheckVector(Vector3(0, 0, 0), Mdl.Frames[1].Coords[0], 0.01, 'the root''s vertex stays');
    CheckVector(Vector3(0, 24, -4), Mdl.Frames[1].Coords[1], 0.05, 'the top joint''s vertex is lifted and turned');
    { Half held by each joint: half the lift (it is on the turn's axis) }
    CheckVector(Vector3(0, 12, 0), Mdl.Frames[1].Coords[2], 0.05, 'a vertex of two joints goes half way');
    CheckVector(Vector3(1, 1, -1), Mdl.Frames[1].Coords[3], 0.01, 'a vertex no joint holds stays as made');
    { The joints are the model's tags, placed for every frame }
    CheckEquals(2, Mdl.TagCount, 'the joints are tags');
    TagNum := Mdl.TagCount - 1;
    Check(Mdl.TagPlace(0, TagNum, TagOrigin, TagRot), 'the top joint has a place');
    CheckVector(Vector3(0, 16, 0), TagOrigin, 0.01, 'where the joint is in the first frame');
    CheckVector(Vector3(5, 0, 0), TagRot.Rotate(Vector3(5, 0, 0)), 0.01, 'not turned there');
    Mdl.TagPlace(1, TagNum, TagOrigin, TagRot);
    CheckVector(Vector3(0, 24, 0), TagOrigin, 0.05, 'lifted in the second');
    CheckVector(Vector3(0, 0, -5), TagRot.Rotate(Vector3(5, 0, 0)), 0.05, 'and turned a quarter to the left');
    { The same in Quake's coordinates, for gettaginfo }
    Mdl.TagAxes(1, TagNum, TagOrigin, AxF, AxL, AxU);
    CheckVector(Vector3(0, 0, 24), TagOrigin, 0.05, 'the joint in Quake''s coordinates');
    CheckVector(Vector3(0, 1, 0), AxF, 0.01, 'its forward axis');
    CheckVector(Vector3(-1, 0, 0), AxL, 0.01, 'its left axis');
    CheckVector(Vector3(0, 0, 1), AxU, 0.01, 'its up axis');
    { Cut short: refused without reading past the end }
    S.Size := OfsJoints + 10;
    S.Position := 0;
    Mdl.Free;
    Mdl := TQuakeMdl.Create('iqmcut');
    Check(not Mdl.LoadFromStream(S), 'an IQM cut short is refused');
  finally
    Mdl.Free;
    S.Free;
  end;
end;

procedure TestAreaGrid;
var
  Game: TQuakeQcGame;
  I, Same, Hits: Integer;
  A, B, Mins, Maxs, Size: TVector3;
  T1, T2: TQuakeTrace;
  Tested: Int64;
begin
  { The area grid gives the traces the entities near them: the same
    results as testing every edict, with far fewer tests }
  StartTest('Area grid for entity traces');
  Game := TQuakeQcGame.Create;
  try
    if not Game.LoadLevel('e1m1', 1, False) then
    begin
      Check(False, 'e1m1 loads in QuakeC mode');
      Exit;
    end;
    for I := 1 to 20 do
      Game.Frame(Default(TQuakeUserCmd), 0, 0, 0.1, False, 0);
    Mins := Game.Bsp.Models[0].Mins;
    Size := Game.Bsp.Models[0].Maxs - Mins;
    RandSeed := 7;
    Same := 0;
    Hits := 0;
    Game.TraceCount := 0;
    Game.TraceTested := 0;
    Tested := 0;
    for I := 1 to 2000 do
    begin
      A := Mins + Vector3(Random * Size.X, Random * Size.Y, Random * Size.Z);
      B := A + Vector3(Random * 600 - 300, Random * 600 - 300, Random * 200 - 100);
      if I mod 2 = 0 then
        Maxs := Vector3(16, 16, 32)
      else
        Maxs := TVector3.Zero;
      Game.UseAreaGrid := True;
      T1 := Game.TraceBoxFor(A, B, -Maxs, Maxs, 0, 0);
      Tested := Game.TraceTested;
      Game.UseAreaGrid := False;
      T2 := Game.TraceBoxFor(A, B, -Maxs, Maxs, 0, 0);
      Game.TraceTested := Tested;
      if (T1.Entity = T2.Entity) and (T1.Fraction = T2.Fraction) and (T1.StartSolid = T2.StartSolid) then
        Inc(Same);
      if T1.Entity > 0 then
        Inc(Hits);
    end;
    CheckEquals(2000, Same, 'traces with and without the grid agree');
    Check(Hits > 5, Format('some of them hit entities (%d)', [Hits]));
    Check(Tested < 2000 * Int64(Game.Progs.NumEdicts) div 8,
      Format('the grid tests few entities (%d per trace of %d edicts)', [Tested div 2000, Game.Progs.NumEdicts]));
  finally
    Game.Free;
  end;
end;

var
  OptTestColor: Integer;

function OptTestHandler(const Args: TStringArray): Integer;
begin
  { -color <shirt> [<pants>]: one or two parameters }
  if Length(Args) < 1 then
    Exit(-1);
  OptTestColor := StrToIntDef(Args[0], 0);
  Result := 1;
  if (Length(Args) > 1) and (StrToIntDef(Args[1], -1) >= 0) then
  begin
    OptTestColor := OptTestColor * 100 + StrToIntDef(Args[1], 0);
    Result := 2;
  end;
end;

function OptTestPage(const Name: String): String;
begin
  if Name = 'warp' then
    Result := 'e1m2'
  else if Name = 'horde' then
    Result := '1'
  else if Name = 'bots' then
    Result := '3'
  else if Name = 'skill' then
    Result := '3'
  else
    Result := '';
end;

procedure TestOptions;
var
  Warp, Demo: String;
  Horde, Coop: Boolean;
  Skill, Bots, Team: Integer;
  FragLimit: Single;
begin
  { GameOptions: the command line table }
  StartTest('Command line options table');
  Warp := '';
  Demo := '';
  Horde := False;
  Coop := False;
  Skill := 1;
  Bots := 0;
  Team := 0;
  FragLimit := 0;
  OptTestColor := -1;
  ClearOptions;
  AddTextOption('warp map', Warp, True);
  AddTextOption('demo', Demo);
  AddFlagOption('horde', Horde, True);
  AddFlagOption('coop', Coop);
  AddIntegerOption('skill', Skill, 1, 0, 3);
  AddIntegerOption('bots', Bots, 0, 0, 16, True);
  AddIntegerOption('teamplay', Team, 0, 0, 2);
  AddNumberOption('fraglimit', FragLimit);
  AddCustomOption('color', @OptTestHandler);
  Check(Length(OptionNames) = 10, Format('the table has its names (%d)', [Length(OptionNames)]));
  Check(ParseOptions(TStringArray.Create('-map', 'e1m1', '--horde', '-skill', '9', '-unknown', 'x', '-teamplay',
    'abc', '--fraglimit', '2.5', '-color', '3', '4', '--demo', 'W:1,Q', '-bots')) = 7,
    'seven options known, an unknown one skipped and one without its value ignored');
  Check((Warp = 'e1m1') and Horde and not Coop, 'a text by its second name and a flag with two dashes');
  Check((Skill = 3) and (Team = 0), 'a whole number is kept in its range, a wrong one is the default');
  Check(Abs(FragLimit - 2.5) < 0.001, 'a number with a decimal point');
  Check(OptTestColor = 304, 'a handler takes its optional second parameter');
  Check((Demo = 'W:1,Q') and (Bots = 0), 'the value after it is not read as an option');
  Horde := False;
  Skill := 1;
  Check(ParseWebOptions(@OptTestPage) = 3, 'the web page gives the options registered for it');
  Check((Warp = 'e1m2') and Horde and (Bots = 3) and (Skill = 1), 'and only those');
  ClearOptions;
end;

procedure TestConsoleCompletion;
var
  Names, Matches: TStringList;
begin
  Names := TStringList.Create;
  Matches := TStringList.Create;
  try
    Names.Add('r_decals');
    Names.Add('r_modellight');
    Names.Add('r_waterwarp');
    Names.Add('records');
    Names.Add('records_reset');
    Names.Add('fov');
    Check(CompleteName('fo', Names, Matches) = 'fov ', 'one match: the name and a space');
    CheckEquals(1, Matches.Count, 'one match listed');
    Check(CompleteName('R_M', Names, Matches) = 'r_modellight ', 'not case sensitive');
    Check(CompleteName('r_', Names, Matches) = 'r_', 'several: nothing more in common');
    CheckEquals(3, Matches.Count, 'the three r_ commands');
    Check(CompleteName('rec', Names, Matches) = 'records', 'several: their common start');
    CheckEquals(2, Matches.Count, 'records and records_reset');
    Check(CompleteName('xyz', Names, Matches) = 'xyz', 'no match: the line stays');
    CheckEquals(0, Matches.Count, 'and nothing is listed');
    Check(CompleteName('fov 1', Names, Matches) = 'fov 1', 'a line with arguments stays');
    Check(CompleteName('', Names, Matches) = '', 'an empty line stays');
  finally
    Names.Free;
    Matches.Free;
  end;
end;

procedure TestLogWatch;
var
  Timer: Single;
begin
  { The WL: action of the test scripts: wait for a log line }
  StartTest('Script waits for log lines');
  StartLogWatch;
  ResetLogWatch;
  Timer := 0;
  Check(ScriptWaitsForLog('client joined', 0.5, Timer) and (Timer = 0.5), 'the script waits while no line has the text');
  LogWatchLine('Test: ' + 'the client joined (1)');
  Check(not ScriptWaitsForLog('client joined', 0.5, Timer) and (Timer = 0), 'and goes on once one has');
  Check(ScriptWaitsForLog('client joined', 0.5, Timer), 'the next wait needs a later line');
  LogWatchLine('Test: ' + 'level changed');
  LogWatchLine('Test: ' + 'the client joined (2)');
  Check(not ScriptWaitsForLog('client joined', 0.5, Timer), 'which it finds');
  Check(ScriptWaitsForLog('level changed', 0.5, Timer), 'a line before the last one found does not count');
  Timer := LogWaitTimeout;
  Check(not ScriptWaitsForLog('level changed', 0.5, Timer) and (Timer = 0), 'a wait gives up after the timeout');
  Check(not ScriptWaitsForLog('', 0.5, Timer), 'an empty text does not wait');
  LogWatchLine('GameInitialize: Parsed AutoTestMap="e1m1" Prefix="x" Demo="WL:Connected,Q"');
  Check(ScriptWaitsForLog('Connected', 0.5, Timer), 'the line that shows the script does not count');
end;

procedure TestSettingsCommands;
var
  Reply: String;
  Lines: TStringList;
begin
  { GameConsole's table: the settings commands every view runs }
  StartTest('Console settings commands');
  VideoSettingsVolatile := True;
  Check(Length(SettingsCommandNames) >= 15, Format('the table has the settings commands (%d)',
    [Length(SettingsCommandNames)]));
  Check(RunSettingsCommand('fov', '110', Reply) and (Round(VideoFov) = 110), 'fov sets the field of view');
  Check(Pos('fov 110', Reply) = 1, 'and answers with the values (' + Reply + ')');
  Check(RunSettingsCommand('fov', '', Reply) and (Round(VideoFov) = 110), 'no argument only shows them');
  Check(RunSettingsCommand('r_lerpmove', '0', Reply) and not MoveLerp and (Reply = 'r_lerpmove 0'),
    'r_lerpmove 0 turns the glide off');
  Check(RunSettingsCommand('r_lerpmove', '1', Reply) and MoveLerp, 'and 1 on again');
  Check(RunSettingsCommand('gl_texture_anisotropy', '9', Reply) and (TextureAnisotropy = 8),
    'the anisotropy takes the nearest setting below');
  Check(not RunSettingsCommand('map', 'e1m1', Reply), 'a view''s own command is not in the table');
  Lines := TStringList.Create;
  try
    SettingsCommandHelp(Lines);
    Check(Lines.Count >= 11, Format('every command has a help line (%d)', [Lines.Count]));
  finally
    Lines.Free;
  end;
  VideoFov := DefaultFov;
  TextureAnisotropy := 4;
end;

procedure TestProgsStateRoundTrip;
var
  Progs, Copy: TQuakeProgs;
  Bsp: TQuakeBsp;
  Mem: TMemoryStream;
  E, Mismatches: Integer;
begin
  StartTest('QuakeC VM state round trip');
  Progs := TQuakeProgs.Create;
  Copy := TQuakeProgs.Create;
  Bsp := TQuakeBsp.Create;
  Mem := TMemoryStream.Create;
  try
    if not Progs.Load or not Bsp.LoadFromPak('maps/e1m1.bsp') then
    begin
      Check(False, 'progs and e1m1 load');
      Exit;
    end;
    Progs.Global(Progs.GTime)^.F := 1.0;
    Progs.SpawnEntities(Bsp.Entities, 1);
    for E := 1 to 20 do
      Progs.RunFrame(0.1);
    Progs.SaveState(Mem);
    Check(Mem.Size > 10000, Format('state saved (%d bytes)', [Mem.Size]));
    Mem.Position := 0;
    Check(Copy.Load, 'second progs loads');
    Check(Copy.LoadState(Mem), 'state loads');
    CheckEquals(Progs.NumEdicts, Copy.NumEdicts, 'edict count');
    CheckNear(Progs.Global(Progs.GTime)^.F, Copy.Global(Copy.GTime)^.F, 1e-6, 'time global');
    Mismatches := 0;
    for E := 0 to Min(Progs.NumEdicts, Copy.NumEdicts) - 1 do
    begin
      if Progs.EdictFree(E) <> Copy.EdictFree(E) then
        Inc(Mismatches)
      else
      if not Progs.EdictFree(E) then
      begin
        if Progs.FieldString(E, Progs.FClassName) <> Copy.FieldString(E, Copy.FClassName) then
          Inc(Mismatches);
        if not TVector3.PerfectlyEquals(Progs.FieldVector(E, Progs.FieldOfs('origin')),
          Copy.FieldVector(E, Copy.FieldOfs('origin'))) then
          Inc(Mismatches);
      end;
    end;
    CheckEquals(0, Mismatches, 'edicts identical after the round trip');
    CheckEquals(Progs.PrecachedModels.Count, Copy.PrecachedModels.Count, 'precached models');
    { The copy keeps running }
    for E := 1 to 10 do
      Copy.RunFrame(0.1);
    CheckNear(Progs.Global(Progs.GTime)^.F + 1.0, Copy.Global(Copy.GTime)^.F, 0.01, 'the copy advances');
  finally
    Mem.Free;
    Bsp.Free;
    Copy.Free;
    Progs.Free;
  end;
end;

procedure TestSaveData;
var
  D, L: TQuakeSaveData;
  Url: String;
begin
  StartTest('Savegame data round trip');
  D := TQuakeSaveData.Create;
  L := TQuakeSaveData.Create;
  try
    D.SetStr('map', 'e1m1');
    D.SetStr('text', 'with spaces = and "quotes"');
    D.SetInt('health', -7);
    D.SetInt('big', 1234567890123);
    D.SetFloat('pitch', -12.5);
    D.SetBool('god', True);
    D.SetVec('origin', Vector3(480.25, -352, 88));
    Url := TempUrl('quaketests_save.sav');
    Check(D.SaveToUrl(Url), 'save');
    Check(L.LoadFromUrl(Url), 'load');
    CheckEqualsStr('e1m1', L.GetStr('map'), 'string');
    CheckEqualsStr('with spaces = and "quotes"', L.GetStr('text'), 'string with punctuation');
    CheckEquals(-7, L.GetInt('health'), 'negative integer');
    CheckEquals(1234567890123, L.GetInt('big'), '64 bit integer');
    CheckNear(-12.5, L.GetFloat('pitch'), 1e-5, 'float');
    Check(L.GetBool('god'), 'boolean');
    CheckVector(Vector3(480.25, -352, 88), L.GetVec('origin', TVector3.Zero), 1e-4, 'vector');
    Check(not L.HasKey('missing'), 'missing key');
    CheckEquals(42, L.GetInt('missing', 42), 'default value');
  finally
    L.Free;
    D.Free;
  end;
end;

type
  TDemoListener = class
    Prints: TStringList;
    ServerInfos: Integer;
    constructor Create;
    destructor Destroy; override;
    procedure OnPrint(const S: String);
    procedure OnServerInfo;
    procedure OnSound(const Entity, Channel, SoundIndex: Integer;
      const Volume, Attenuation: Single; const Origin: TVector3);
  public
    LastSoundEntity, LastSoundChannel, LastSoundIndex: Integer;
    LastSoundOrigin: TVector3;
    { svc_pointparticles / svc_trailparticles }
    Effects, Trails, LastEffectNum, LastEffectCount: Integer;
    LastEffectA, LastEffectB: TVector3;
    procedure OnEffect(const Trail: Boolean; const Num: Integer; const A, B: TVector3; const Count: Integer);
  end;

constructor TDemoListener.Create;
begin
  inherited Create;
  Prints := TStringList.Create;
end;

destructor TDemoListener.Destroy;
begin
  Prints.Free;
  inherited Destroy;
end;

procedure TDemoListener.OnEffect(const Trail: Boolean; const Num: Integer; const A, B: TVector3;
  const Count: Integer);
begin
  if Trail then
    Inc(Trails)
  else
    Inc(Effects);
  LastEffectNum := Num;
  LastEffectCount := Count;
  LastEffectA := A;
  LastEffectB := B;
end;

procedure TDemoListener.OnPrint(const S: String);
begin
  Prints.Add(S);
end;

procedure TDemoListener.OnServerInfo;
begin
  Inc(ServerInfos);
end;

procedure TDemoListener.OnSound(const Entity, Channel, SoundIndex: Integer;
  const Volume, Attenuation: Single; const Origin: TVector3);
begin
  LastSoundEntity := Entity;
  LastSoundChannel := Channel;
  LastSoundIndex := SoundIndex;
  LastSoundOrigin := Origin;
end;

procedure TestDemoRoundTrip;
var
  W: TQuakeDemoWriter;
  R: TQuakeDemoReader;
  Listener: TDemoListener;
  CD: TDemoClientData;
  State: TDemoEntityState;
  Url: String;
  I, PlayerModel: Integer;
begin
  StartTest('Demo writer / reader round trip');
  W := TQuakeDemoWriter.Create;
  R := TQuakeDemoReader.Create;
  Listener := TDemoListener.Create;
  try
    W.BeginLevel('maps/e1m1.bsp', 'Test level', Vector3(0, 90, 0), 5, 2);
    PlayerModel := W.ModelIndex('progs/player.mdl');
    Check(PlayerModel > 1, 'model index after the map');
    CD := Default(TDemoClientData);
    CD.Health := 77;
    CD.Armor := 50;
    CD.ViewHeight := 22;
    CD.Velocity := Vector3(1, 2, 3);
    CD.Ammo := 25;
    CD.Shells := 25;
    State := Default(TDemoEntityState);
    State.ModelIndex := PlayerModel;
    for I := 0 to 4 do
    begin
      W.BeginFrame(1.0 + I * 0.1);
      W.WriteClientData(CD);
      State.Origin := Vector3(100 + I * 10, 200, 300);
      State.Angles := Vector3(0, 90, 0);
      State.Frame := I;
      W.WriteEntity(1, State);
      if I = 1 then
        W.WritePrint('hello demo');
      if I = 2 then
        W.WriteTempEntity(TE_EXPLOSION, Vector3(1, 2, 3));
      W.EndFrame(Vector3(0, 90, 0));
    end;
    Url := TempUrl('quaketests_demo.dem');
    Check(W.SaveToUrl(Url), 'demo saved');

    R.OnPrint := @Listener.OnPrint;
    R.OnServerInfo := @Listener.OnServerInfo;
    Check(R.Load(Url), 'demo loads');
    for I := 1 to 40 do
      R.Advance(0.05);
    CheckEquals(1, Listener.ServerInfos, 'one serverinfo');
    CheckEqualsStr('Test level', R.LevelName, 'level name');
    CheckEqualsStr('maps/e1m1.bsp', R.ModelName(1), 'model 1 is the map');
    CheckEqualsStr('progs/player.mdl', R.ModelName(PlayerModel), 'player model');
    { The writer greets at the level start, then the print of frame 1 }
    CheckEquals(2, Listener.Prints.Count, 'print count');
    if Listener.Prints.Count > 1 then
      CheckEqualsStr('hello demo', Listener.Prints[1], 'print text');
    CheckEquals(77, R.ClientData.Health, 'health');
    CheckEquals(50, R.ClientData.Armor, 'armor');
    CheckEquals(25, R.ClientData.Shells, 'shells');
    Check(Length(R.Entities) > 1, 'entities parsed');
    if Length(R.Entities) > 1 then
    begin
      CheckEquals(PlayerModel, R.Entities[1].Msg[0].ModelIndex, 'entity model');
      CheckVector(Vector3(140, 200, 300), R.Entities[1].Msg[0].Origin, 0.2, 'last entity origin');
      CheckEquals(4, R.Entities[1].Msg[0].Frame, 'last entity frame');
    end;
    Check(R.Finished, 'demo finished');
  finally
    Listener.Free;
    R.Free;
    W.Free;
  end;
end;

procedure TestDemoFitzQuake;
var
  W: TQuakeDemoWriter;
  R: TQuakeDemoReader;
  Listener: TDemoListener;
  CD: TDemoClientData;
  State: TDemoEntityState;
  Url: String;
  I, BigModel, BigSound: Integer;
begin
  StartTest('Demo round trip with FitzQuake 16-bit numbers (protocol 666)');
  W := TQuakeDemoWriter.Create;
  R := TQuakeDemoReader.Create;
  Listener := TDemoListener.Create;
  try
    W.BeginLevel('maps/big.bsp', 'Big level', Vector3(0, 0, 0), 0, 0);
    BigModel := 0;
    for I := 1 to 300 do
      BigModel := W.ModelIndex(Format('progs/m%d.mdl', [I]));
    BigSound := 0;
    for I := 1 to 280 do
      BigSound := W.SoundIndex(Format('misc/s%d.wav', [I]));
    Check(BigModel > 255, Format('model index above 255 (%d)', [BigModel]));
    Check(BigSound > 255, Format('sound index above 255 (%d)', [BigSound]));
    CD := Default(TDemoClientData);
    CD.ViewHeight := 22;
    CD.Health := 100;
    CD.Weapon := BigModel;
    CD.Armor := 300;
    CD.Cells := 400;
    CD.WeaponFrame := 260;
    State := Default(TDemoEntityState);
    { The first state is the baseline (svc_spawnbaseline2), the second an update }
    for I := 0 to 1 do
    begin
      W.BeginFrame(1.0 + I * 0.1);
      W.WriteClientData(CD);
      State.ModelIndex := BigModel - I;
      State.Frame := 270 + I;
      State.Origin := Vector3(10, 20, 30 + I);
      { FitzQuake's entity alpha: in the baseline, then changed }
      State.Alpha := 100 + I * 50;
      W.WriteEntity(700, State);
      W.WriteSound(9000, 5, BigSound, 1, 1, Vector3(1, 2, 3));
      W.EndFrame(TVector3.Zero);
    end;
    Url := TempUrl('quaketests_fitz.dem');
    Check(W.SaveToUrl(Url), 'demo saved');

    R.OnSound := @Listener.OnSound;
    Check(R.Load(Url), 'demo loads');
    for I := 1 to 40 do
      R.Advance(0.05);
    CheckEquals(ProtocolFitzQuake, R.Protocol, 'the level is protocol 666');
    CheckEqualsStr(Format('progs/m%d.mdl', [300]), R.ModelName(BigModel), 'model above 255 in the serverinfo');
    CheckEquals(BigModel, R.Entities[700].Baseline.ModelIndex, 'baseline model above 255');
    CheckEquals(270, R.Entities[700].Baseline.Frame, 'baseline frame above 255');
    CheckEquals(BigModel - 1, R.Entities[700].Msg[0].ModelIndex, 'updated model above 255');
    CheckEquals(271, R.Entities[700].Msg[0].Frame, 'updated frame above 255');
    CheckEquals(100, R.Entities[700].Baseline.Alpha, 'baseline alpha');
    CheckEquals(150, R.Entities[700].Msg[0].Alpha, 'updated alpha');
    CheckEquals(BigModel, R.ClientData.Weapon, 'weapon model above 255');
    CheckEquals(300, R.ClientData.Armor, 'armor above 255');
    CheckEquals(400, R.ClientData.Cells, 'cells above 255');
    CheckEquals(260, R.ClientData.WeaponFrame, 'weapon frame above 255');
    CheckEquals(9000, Listener.LastSoundEntity, 'sound entity from 8192');
    CheckEquals(5, Listener.LastSoundChannel, 'sound channel');
    CheckEquals(BigSound, Listener.LastSoundIndex, 'sound above 255');
    Check(R.Finished, 'demo finished');
  finally
    Listener.Free;
    R.Free;
    W.Free;
  end;
end;

procedure TestBindings;
var
  Ev: TInputPressRelease;
begin
  StartTest('Bindings round trip (user config)');
  InitializeBindings;
  Check(Bindings[qbJump] <> nil, 'bindings created');
  if Bindings[qbJump] = nil then
    Exit;
  Check((Bindings[qbJump].Key1 = keySpace), 'jump defaults to Space');
  Ev := InputKey(TVector2.Zero, keyJ, 'j', []);
  Check(AssignBinding(qbJump, Ev), 'rebind jump to J');
  Check((Bindings[qbJump].Key1 = keyJ) and not (Bindings[qbJump].Key1 = keySpace), 'jump is J now');
  Check(Pos('J', BindingDescription(qbJump)) > 0, 'description names J: ' + BindingDescription(qbJump));
  { Back to the default in memory, then the saved config brings J back }
  Bindings[qbJump].MakeDefault;
  Check((Bindings[qbJump].Key1 = keySpace), 'default restored in memory');
  BindingList.LoadFromConfig(UserConfig, 'bindings');
  Check((Bindings[qbJump].Key1 = keyJ), 'the saved binding loads');
  Ev := InputMouseButton(TVector2.Zero, buttonRight, 0, []);
  Check(AssignBinding(qbUse, Ev), 'rebind use to the right mouse button');
  Check(Bindings[qbUse].IsEvent(Ev), 'use is the right mouse button');
  ResetBindings;
  Check((Bindings[qbJump].Key1 = keySpace) and (Bindings[qbUse].Key1 = keyE), 'reset to defaults');
end;

{ The player walks the same at any frame rate: Quake's movement needs steps
  of at least MinPhysicsStep, shorter frames add up }
procedure TestPhysicsFrameRate;
const
  Rates: array[0..4] of Integer = (30, 72, 144, 1000, 3000);
var
  Bsp: TQuakeBsp;
  Start: TQuakeEntity;
  Phys: TQuakePlayerPhysics;
  Cmd: TQuakeUserCmd;
  Rate, Frame: Integer;
  Reference: TVector3;
  AlwaysOnGround: Boolean;
  T: TQuakeTrace;

  { 1 s standing, then 1.5 s forward down the start ramp, then 1 s to stop }
  procedure Walk(const Fps: Integer);
  var
    I: Integer;
    Time: Single;
  begin
    Phys.Teleport(Start.Origin);
    Cmd := Default(TQuakeUserCmd);
    AlwaysOnGround := True;
    Time := 0;
    for I := 1 to Round(3.5 * Fps) do
    begin
      if (Time >= 1) and (Time < 2.5) then
        Cmd.ForwardMove := ClForwardSpeed
      else
        Cmd.ForwardMove := 0;
      Phys.Move(Cmd, 90, 0, 1 / Fps);
      Time := Time + 1 / Fps;
      if (Time > 0.5) and (Time < 1) and not Phys.OnGround then
        AlwaysOnGround := False;
    end;
  end;

begin
  StartTest('Player physics at any frame rate (e1m1)');
  Bsp := TQuakeBsp.Create;
  Phys := TQuakePlayerPhysics.Create;
  try
    Check(Bsp.LoadFromPak('maps/e1m1.bsp'), 'e1m1.bsp loads');
    Start := Bsp.FindEntity('info_player_start');
    if Start = nil then
      Exit;
    Phys.Bsp := Bsp;
    Walk(72);
    Reference := Phys.Origin;
    Check(Reference.Y > Start.Origin.Y + 300, Format('the 72 fps walk goes down the ramp (%s)', [Reference.ToString]));
    for Rate in Rates do
    begin
      Walk(Rate);
      CheckVector(Reference, Phys.Origin, 8, Format('%d fps ends where 72 fps does', [Rate]));
      Check(AlwaysOnGround, Format('%d fps: standing still stays on the ground', [Rate]));
      Check(Phys.OnGround, Format('%d fps: on the ground at the end', [Rate]));
      T := Bsp.TraceHull(1, 0, TVector3.Zero, Phys.Origin, Phys.Origin);
      Check(not T.StartSolid, Format('%d fps: not stuck in the floor', [Rate]));
    end;
    { Shorter calls than a step wait for it: nothing moves yet }
    Phys.Teleport(Start.Origin + Vector3(0, 0, 32));
    Frame := 0;
    while Frame < 5 do
    begin
      Phys.Move(Cmd, 90, 0, 0.001);
      Inc(Frame);
    end;
    CheckNear(Start.Origin.Z + 32, Phys.Origin.Z, 1e-4, '5 ms of 1 ms calls wait for a step');
    Phys.Move(Cmd, 90, 0, 0.002);
    Check(Phys.Origin.Z < Start.Origin.Z + 32, 'the 7th ms runs the step (falling)');
  finally
    Phys.Free;
    Bsp.Free;
  end;
end;

{ Every sample of the pak loads with the engine's WAV reader: many original
  ones end with a broken chunk (a LIST declaring gigabytes), which made the
  reader fail and, on WebAssembly, stopped the game (the pak cleans them) }
procedure TestSoundFiles;
var
  Files: TStringList;
  I, Failed: Integer;
  F: TSoundFile;
begin
  StartTest('Every sample loads through quakepak:');
  Files := Pak.FindFiles('sound/', '.wav');
  try
    Check(Files.Count > 100, Format('the pak has samples (%d)', [Files.Count]));
    Failed := 0;
    for I := 0 to Files.Count - 1 do
    begin
      try
        F := TSoundFile.Create('quakepak:/' + Files[I]);
        try
          if F.DataSize = 0 then
          begin
            Inc(Failed);
            WriteLn('  no sound data: ', Files[I]);
          end;
        finally
          F.Free;
        end;
      except
        on E: Exception do
        begin
          Inc(Failed);
          WriteLn('  cannot load ', Files[I], ': ', E.Message);
        end;
      end;
    end;
    CheckEquals(0, Failed, Format('samples that do not load (of %d)', [Files.Count]));
  finally
    Files.Free;
  end;
end;

{ FitzQuake's svc_skybox and svc_fog: the level's sky and fog in the
  signon and a change during the level, and a stuffed fog command }
procedure TestUIScale;
begin
  StartTest('UI scale for the screen size and density (GameScreen)');
  CheckNear(1.0, ComputeUIScale(1600, 900, 1), 0.001, 'a 1600 x 900 desktop window keeps the design size');
  CheckNear(0.8, ComputeUIScale(1280, 720, 1), 0.001, 'a smaller desktop window encloses the design');
  CheckNear(1.2, ComputeUIScale(1920, 1080, 1.5), 0.001, 'a 150% desktop: the enclosing scale is readable');
  { A phone of 844 x 390 CSS pixels at devicePixelRatio 3 }
  CheckNear(2.1, ComputeUIScale(2532, 1170, 3), 0.001, 'a landscape phone: readable text, not the 1.3 of enclosing');
  CheckNear(1170 / 800, ComputeUIScale(1170, 2532, 3), 0.001, 'a portrait phone: capped by the width');
  Check(1170 / ComputeUIScale(1170, 2532, 3) >= 799.9, 'a portrait phone keeps 800 design units across');
  Check(1170 / ComputeUIScale(2532, 1170, 3) >= 479.9, 'a landscape phone keeps 480 design units high');
  CheckNear(1.0, ComputeUIScale(0, 0, 3), 0.001, 'no window yet: 1');
end;

procedure TestDemoLargeCoords;
var
  W: TQuakeDemoWriter;
  R: TQuakeDemoReader;
  Listener: TDemoListener;
  CD: TDemoClientData;
  State: TDemoEntityState;
  Url: String;
  I, Snd: Integer;

  function WriteDemo(const Name: String; const Large: Boolean): String;
  var
    J: Integer;
  begin
    W := TQuakeDemoWriter.Create;
    try
      W.BeginLevel('maps/far.bsp', 'Far level', Vector3(0, 0, 0), 0, 0, Large);
      Snd := W.SoundIndex('misc/far.wav');
      CD := Default(TDemoClientData);
      CD.ViewHeight := 22;
      CD.Health := 100;
      State := Default(TDemoEntityState);
      State.ModelIndex := W.ModelIndex('progs/player.mdl');
      { The baseline far away, then moving further }
      for J := 0 to 39 do
      begin
        W.BeginFrame(1.0 + J * 0.1);
        W.WriteClientData(CD);
        State.Origin := Vector3(9000.5, -12000.25, 5000 + J);
        State.Angles := Vector3(-10, 200.5 + J, 0);
        W.WriteEntity(1, State);
        if J = 20 then
          W.WriteSound(1, 1, Snd, 1, 1, Vector3(-8191.5, 7000.125, 4200));
        W.EndFrame(TVector3.Zero);
      end;
      Result := TempUrl(Name);
      Check(W.SaveToUrl(Result), 'demo saved');
    finally
      FreeAndNil(W);
    end;
  end;

begin
  StartTest('Demo round trip beyond 16-bit coordinates (protocol 999)');
  Listener := TDemoListener.Create;
  R := TQuakeDemoReader.Create;
  try
    Url := WriteDemo('quaketests_far.dem', True);
    R.OnSound := @Listener.OnSound;
    Check(R.Load(Url), 'demo loads');
    for I := 1 to 120 do
      R.Advance(0.05);
    CheckEquals(ProtocolRMQ, R.Protocol, 'a level beyond 16-bit coordinates is protocol 999');
    CheckEquals(RMQProtocolFlags, R.ProtocolFlags, 'float coordinates and 16-bit angles');
    CheckNear(9000.5, R.Entities[1].Baseline.Origin.X, 0.001, 'baseline x beyond 4096');
    CheckNear(-12000.25, R.Entities[1].Baseline.Origin.Y, 0.001, 'baseline y beyond -4096');
    CheckNear(5000, R.Entities[1].Baseline.Origin.Z, 0.001, 'baseline z');
    CheckNear(5039, R.Entities[1].Msg[0].Origin.Z, 0.001, 'updated z beyond 4096');
    CheckNear(9000.5, R.Entities[1].Msg[0].Origin.X, 0.001, 'unchanged x from the baseline');
    { 16-bit angles: 360 / 65536 degrees apart }
    CheckNear(-10, R.Entities[1].Msg[0].Angles.X, 0.01, 'pitch in 16 bits');
    CheckNear(239.5 - 360, R.Entities[1].Msg[0].Angles.Y, 0.01, 'yaw in 16 bits');
    CheckVector(Vector3(-8191.5, 7000.125, 4200), Listener.LastSoundOrigin, 0.001, 'sound origin beyond 4096');
    Check(R.Finished, 'demo finished');

    { Without the flag the level stays protocol 15, its coordinates 16-bit }
    FreeAndNil(R);
    R := TQuakeDemoReader.Create;
    Url := WriteDemo('quaketests_near.dem', False);
    Check(R.Load(Url), 'protocol 15 demo loads');
    for I := 1 to 120 do
      R.Advance(0.05);
    CheckEquals(ProtocolNetQuake, R.Protocol, 'a level within 16-bit coordinates stays protocol 15');
    CheckNear(4095.875, R.Entities[1].Msg[0].Origin.Z, 0.001, '16-bit coordinates stop at 4095.875');
  finally
    R.Free;
    Listener.Free;
  end;
end;

procedure TestDemoEffects;
var
  W: TQuakeDemoWriter;
  R: TQuakeDemoReader;
  L: TDemoListener;
  CD: TDemoClientData;
  State: TDemoEntityState;
  Url: String;
  I: Integer;
begin
  { A mod's effectinfo.txt effects in a demo }
  StartTest('Demo effects (svc_pointparticles, svc_trailparticles)');
  W := TQuakeDemoWriter.Create;
  R := TQuakeDemoReader.Create;
  L := TDemoListener.Create;
  try
    W.BeginLevel('maps/fx.bsp', 'Effects level', Vector3(0, 0, 0), 0, 0);
    CD := Default(TDemoClientData);
    CD.ViewHeight := 22;
    CD.Health := 100;
    State := Default(TDemoEntityState);
    State.ModelIndex := W.ModelIndex('progs/player.mdl');
    for I := 0 to 19 do
    begin
      W.BeginFrame(1.0 + I * 0.1);
      W.WriteClientData(CD);
      W.WriteEntity(1, State);
      if I = 5 then
        W.WritePointParticles(7, Vector3(100, -200.5, 64), Vector3(0, 0, 120), 12);
      if I = 8 then
        W.WriteTrailParticles(3, 9, Vector3(10, 20, 30), Vector3(40, 50, 60.25));
      { svc_attachment: entity 7 on tag 2 of entity 1, then let go; one
        that names itself or an entity out of range is not taken }
      if I = 6 then
      begin
        W.WriteAttachment(7, 1, 2);
        W.WriteAttachment(9, 1, 0);
        W.WriteAttachment(8, 8, 1);
        W.WriteAttachment(8, 30000, 1);
      end;
      if I = 12 then
        W.WriteAttachment(9, 0, 0);
      W.EndFrame(TVector3.Zero);
    end;
    Url := TempUrl('quaketests_fx.dem');
    Check(W.SaveToUrl(Url), 'demo saved');
    R.OnEffect := @L.OnEffect;
    Check(R.Load(Url), 'demo loads');
    for I := 1 to 60 do
      R.Advance(0.05);
    CheckEquals(1, L.Effects, 'one point effect');
    CheckEquals(1, L.Trails, 'one trail');
    CheckEquals(3, L.LastEffectNum, 'the trail''s effect number');
    CheckVector(Vector3(10, 20, 30), L.LastEffectA, 0.01, 'its start');
    CheckVector(Vector3(40, 50, 60.25), L.LastEffectB, 0.13, 'its end');
    CheckEquals(3, R.AttachMessages, 'the attachment messages that can be taken');
    Check((R.Entities[7].AttachEnt = 1) and (R.Entities[7].AttachTag = 2), 'an entity on a tag of another one');
    CheckEquals(0, R.Entities[9].AttachEnt, 'and one that was let go again');
    CheckEquals(0, R.Entities[8].AttachEnt, 'not on itself');
  finally
    L.Free;
    R.Free;
    W.Free;
  end;
end;

procedure TestDemoFogSkybox;
var
  W: TQuakeDemoWriter;
  R: TQuakeDemoReader;
  CD: TDemoClientData;
  State: TDemoEntityState;
  Url: String;
  I: Integer;
begin
  StartTest('Demo fog and skybox (svc_fog, svc_skybox)');
  W := TQuakeDemoWriter.Create;
  R := TQuakeDemoReader.Create;
  try
    W.BeginLevel('maps/fog.bsp', 'Fog level', Vector3(0, 0, 0), 0, 0);
    W.SetLevelEnvironment('test', True, 0.1, Vector3(0.5, 0.35, 0.25));
    CD := Default(TDemoClientData);
    CD.ViewHeight := 22;
    CD.Health := 100;
    { 4 s of frames, the change 3 s in; the first entity update completes
      the signon (CL_ParseUpdate), from there playback follows the time }
    State := Default(TDemoEntityState);
    State.ModelIndex := W.ModelIndex('progs/player.mdl');
    for I := 0 to 39 do
    begin
      W.BeginFrame(1.0 + I * 0.1);
      W.WriteClientData(CD);
      W.WriteEntity(1, State);
      if I = 30 then
      begin
        W.WriteFog(0.2, Vector3(0.1, 0.2, 0.6));
        W.WriteSkybox('other');
      end;
      W.EndFrame(TVector3.Zero);
    end;
    Url := TempUrl('quaketests_fog.dem');
    Check(W.SaveToUrl(Url), 'demo saved');

    Check(R.Load(Url), 'demo loads');
    for I := 1 to 5 do
      R.Advance(0.05);
    CheckEquals(ProtocolFitzQuake, R.Protocol, 'a level with sky and fog is protocol 666');
    CheckEqualsStr('test', R.SkyboxName, 'the level''s skybox in the signon');
    Check(R.SkyboxChanged and R.FogChanged, 'the signon sets the changed flags');
    CheckNear(0.1, R.FogDensity, 0.005, 'the level''s fog density');
    CheckVector(Vector3(0.5, 0.35, 0.25), R.FogColor, 0.01, 'the level''s fog color');
    R.SkyboxChanged := False;
    R.FogChanged := False;
    for I := 1 to 60 do
      R.Advance(0.05);
    Check(R.SkyboxChanged and R.FogChanged, 'the change during the level sets the flags again');
    CheckEqualsStr('other', R.SkyboxName, 'the new skybox');
    CheckNear(0.2, R.FogDensity, 0.005, 'the new fog density');
    CheckVector(Vector3(0.1, 0.2, 0.6), R.FogColor, 0.01, 'the new fog color');

    { Mods change the fog by stuffcmd }
    R.FogChanged := False;
    R.ParseStuffText('echo hello' + #10 + 'fog 0.05 1 0 0.5;bf' + #10);
    Check(R.FogChanged, 'a stuffed fog command');
    CheckNear(0.05, R.FogDensity, 1e-5, 'stuffed fog density');
    CheckVector(Vector3(1, 0, 0.5), R.FogColor, 1e-5, 'stuffed fog color');
    R.ParseStuffText('fog 0.3' + #10);
    CheckNear(0.3, R.FogDensity, 1e-5, 'fog <density> keeps the color');
    CheckVector(Vector3(1, 0, 0.5), R.FogColor, 1e-5, 'the color kept');
    R.FogChanged := False;
    R.ParseStuffText('fog 0.1 0.2' + #10);
    Check(not R.FogChanged, 'a fog command of three words is ignored');
    { The progs send a command in pieces: it runs at the end of the line }
    R.ParseStuffText('fog ');
    R.ParseStuffText('0.4');
    Check(not R.FogChanged, 'half a command waits for the rest');
    R.ParseStuffText(' 0 1 0' + #10);
    Check(R.FogChanged, 'the whole line runs');
    CheckNear(0.4, R.FogDensity, 1e-5, 'the density sent in pieces');
    CheckVector(Vector3(0, 1, 0), R.FogColor, 1e-5, 'the color sent in pieces');
  finally
    R.Free;
    W.Free;
  end;
end;

procedure TestVideo;
var
  T, B, MinB, MaxB: Single;
  Crossings: Integer;
  Prev: Single;
begin
  StartTest('Video options (fov, view bob)');
  VideoFov := 90;
  CheckNear(73.74, RadToDeg(VerticalFov), 0.01, 'fov 90 at 4:3 is 73.74 degrees vertically');
  VideoFov := 120;
  Check(RadToDeg(VerticalFov) > 100, 'a wider fov widens the vertical one too');
  VideoFov := 90;

  ViewBob := DefaultViewBob;
  CheckNear(0, CalcViewBob(1.23, TVector3.Zero), 1e-6, 'no bob standing still');
  CheckNear(0, CalcViewBob(1.23, Vector3(0, 0, -300)), 1e-6, 'no bob falling straight down');
  { Running at 320: 6.4 units, 0.3 of it plus 0.7 of it on the sine, clamped to 4 }
  MinB := 100;
  MaxB := -100;
  Crossings := 0;
  Prev := CalcViewBob(0, Vector3(320, 0, 0));
  T := 0;
  while T < 1.2 do
  begin
    B := CalcViewBob(T, Vector3(320, 0, 0));
    MinB := Min(MinB, B);
    MaxB := Max(MaxB, B);
    if (Prev < 0) <> (B < 0) then
      Inc(Crossings);
    Prev := B;
    T := T + 0.001;
  end;
  CheckNear(4, MaxB, 1e-3, 'running bob tops out at the clamp of 4');
  CheckNear(-2.56, MinB, 0.01, 'running bob bottoms at 6.4 * (0.3 - 0.7)');
  CheckEquals(4, Crossings, 'two bob cycles in 1.2 s (cl_bobcycle 0.6)');
  ViewBob := 0;
  CheckNear(0, CalcViewBob(0.4, Vector3(320, 0, 0)), 1e-6, 'cl_bob 0 turns it off');
  ViewBob := DefaultViewBob;
end;

{ Controller glyphs: the pad family from the controller's name, the button
  names by position and the menus' confirm button }
procedure TestPadGlyphs;
begin
  StartTest('Pad glyphs');
  Check(PadFamilyOfName('Xbox Wireless Controller') = pfXbox, 'an Xbox pad');
  Check(PadFamilyOfName('Microsoft X-Box 360 pad') = pfXbox, 'an Xbox 360 pad');
  Check(PadFamilyOfName('Sony Interactive Entertainment Wireless Controller') = pfPlayStation, 'a DualShock 4');
  Check(PadFamilyOfName('Wireless Controller') = pfPlayStation, 'a DualShock 4 by its short name');
  Check(PadFamilyOfName('DualSense Wireless Controller') = pfPlayStation, 'a DualSense');
  Check(PadFamilyOfName('Nintendo Switch Pro Controller') = pfNintendo, 'a Switch Pro Controller');
  Check(PadFamilyOfName('Joy-Con (L/R)') = pfNintendo, 'Joy-Cons');
  Check(PadFamilyOfName('Logitech Gamepad F310') = pfXbox, 'an unknown pad has Xbox names');
  CheckEqualsStr('A', PadButtonLabel(pfXbox, gbSouth), 'Xbox south is A');
  CheckEqualsStr('Cross', PadButtonLabel(pfPlayStation, gbSouth), 'PlayStation south is Cross');
  CheckEqualsStr('B', PadButtonLabel(pfNintendo, gbSouth), 'Nintendo south is B');
  CheckEqualsStr('A', PadButtonLabel(pfNintendo, gbEast), 'Nintendo east is A');
  CheckEqualsStr('Triangle', PadButtonLabel(pfPlayStation, gbNorth), 'PlayStation north is Triangle');
  CheckEqualsStr('R1', PadButtonLabel(pfPlayStation, gbRightBumper), 'PlayStation right bumper is R1');
  CheckEqualsStr('+', PadButtonLabel(pfNintendo, gbMenu), 'Nintendo menu is +');
  GamepadConfirm := pcAuto;
  GamepadLayout := plNintendo;
  Check((GamepadConfirmButton = gbEast) and (GamepadBackButton = gbSouth), 'Nintendo confirms with A on the east');
  GamepadLayout := plPlayStation;
  Check((GamepadConfirmButton = gbSouth) and (GamepadBackButton = gbEast), 'PlayStation confirms with Cross');
  GamepadConfirm := pcEast;
  Check(GamepadConfirmButton = gbEast, 'the confirm option swaps it');
  GamepadConfirm := pcAuto;
  GamepadLayout := plAuto;
end;

procedure TestGamepad;
var
  Camera: TCastleCamera;
  Forward, Side: Single;

  function Yaw: Single;
  begin
    Result := RadToDeg(ArcTan2(-Camera.Direction.Z, Camera.Direction.X));
  end;

  function Pitch: Single;
  begin
    Result := RadToDeg(ArcSin(Camera.Direction.Y));
  end;

  procedure ResetCamera;
  begin
    Camera.SetWorldView(TVector3.Zero, Vector3(1, 0, 0), Vector3(0, 1, 0));
  end;

begin
  StartTest('Gamepad (virtual controller)');
  GamepadSensitivity := 1.0;
  GamepadDeadZone := DefaultGamepadDeadZone;
  GamepadInvertLook := False;
  Camera := TCastleCamera.Create(nil);
  try
    { Dead zone: inside it nothing, the rest rescaled so the edge stays 1 }
    CheckNear(0, ApplyDeadZone(0.15), 1e-6, 'inside the dead zone');
    CheckNear(0.5, ApplyDeadZone(0.6), 1e-5, 'half way past the dead zone');
    CheckNear(-1, ApplyDeadZone(-1), 1e-6, 'full deflection');

    SetVirtualSticks(Vector2(0.6, 1.0), TVector2.Zero);
    Check(GamepadConnected, 'the virtual controller counts as connected');
    GamepadMove(Forward, Side);
    CheckNear(1, Forward, 1e-5, 'left stick forward');
    CheckNear(0.5, Side, 1e-5, 'left stick side');

    { Split-screen: one pad belongs to the second player; the keyboard
      player gets none of it }
    Check((PlayerController(2) <> nil) and (PlayerController(2) = PlayerController(0)),
      'the only pad is the second player''s');
    Check(PlayerController(1) = nil, 'the keyboard player has no pad of one');
    GamepadMove(Forward, Side, 2);
    CheckNear(1, Forward, 1e-5, 'the second player walks with the stick');
    GamepadMove(Forward, Side, 1);
    Check((Forward = 0) and (Side = 0), 'the stick does not walk the first player');
    { The container copies a virtual press into Pressed every frame }
    Controllers[0].Pressed[gbSouth] := True;
    UpdateGamepad(1);
    UpdateGamepad(2);
    Check(GamepadJustPressed(gbSouth, 2) and not GamepadJustPressed(gbSouth, 1),
      'a button is the second player''s alone');
    Check(BindingHeld(qbJump, nil, 2) and not BindingHeld(qbJump, nil, 1), 'the pad jumps the second player');
    Controllers[0].Pressed[gbSouth] := False;
    UpdateGamepad(2);

    { Four players, three pads: the gamepad players take them in order }
    SetVirtualPadCount(3);
    SplitPlayerCount := 4;
    Check((PlayerController(1) = nil) and (PlayerController(2) = Controllers[0]) and
      (PlayerController(3) = Controllers[1]) and (PlayerController(4) = Controllers[2]),
      'four players: pads 1, 2 and 3 for players 2, 3 and 4');
    Check(PadPlayer(2) = 4, 'the third pad is player 4''s');
    { Two players, three pads: the first is the keyboard player's, one is free }
    SplitPlayerCount := 2;
    Check((PlayerController(1) = Controllers[0]) and (PlayerController(2) = Controllers[1]) and
      (PadPlayer(2) = 0), 'two players, three pads: the third is free (it joins with Start)');
    SetVirtualPadCount(1);

    { Right stick right for 0.5 s: 160 deg/s turns 80 deg to the right }
    ResetCamera;
    SetVirtualSticks(TVector2.Zero, Vector2(1, 0));
    GamepadTurnCamera(Camera, 0.5);
    CheckNear(-80, Yaw, 0.1, 'turn right at sensitivity 1');
    GamepadSensitivity := 2.0;
    ResetCamera;
    GamepadTurnCamera(Camera, 0.5);
    CheckNear(-160, Yaw, 0.1, 'turn right at sensitivity 2');
    GamepadSensitivity := 1.0;

    { Right stick up for 0.25 s looks up 22.5 deg, inverted down }
    ResetCamera;
    SetVirtualSticks(TVector2.Zero, Vector2(0, 1));
    GamepadTurnCamera(Camera, 0.25);
    CheckNear(22.5, Pitch, 0.1, 'look up');
    GamepadInvertLook := True;
    ResetCamera;
    GamepadTurnCamera(Camera, 0.25);
    CheckNear(-22.5, Pitch, 0.1, 'inverted look goes down');
    GamepadInvertLook := False;

    { The pitch stops at 85 deg }
    ResetCamera;
    GamepadTurnCamera(Camera, 5);
    CheckNear(85, Pitch, 0.1, 'pitch clamped');

    { A small dead zone lets a light touch through }
    GamepadDeadZone := 0.1;
    ResetCamera;
    SetVirtualSticks(TVector2.Zero, Vector2(0.15, 0));
    GamepadTurnCamera(Camera, 1);
    Check(Abs(Yaw) > 1, Format('light touch turns with dead zone 0.1 (yaw %.2f)', [Yaw]));
    GamepadDeadZone := DefaultGamepadDeadZone;
    ResetCamera;
    GamepadTurnCamera(Camera, 1);
    CheckNear(0, Yaw, 1e-4, 'light touch ignored with dead zone 0.2');
    SetVirtualSticks(TVector2.Zero, TVector2.Zero);

    { The tuning is saved in the user config (only what differs from the defaults) }
    GamepadSensitivity := 2.0;
    GamepadInvertLook := True;
    SaveGamepadSettings;
    CheckNear(2.0, UserConfig.GetFloat('gamepad/sensitivity', 1.0), 1e-5, 'sensitivity saved');
    Check(UserConfig.GetValue('gamepad/invert_look', False), 'invert look saved');
    GamepadSensitivity := 1.0;
    GamepadInvertLook := False;
    SaveGamepadSettings;
    Check(not UserConfig.GetValue('gamepad/invert_look', False), 'defaults written back');
  finally
    Camera.Free;
  end;
end;

procedure TestWebSocket;
begin
  StartTest('WebSocket handshake');
  { The example of RFC 6455 section 1.3 }
  CheckEqualsStr('s3pPLMBiTxaQ9kYGzzhZRbK+xOo=', WebSocketAcceptKey('dGhlIHNhbXBsZSBub25jZQ=='), 'accept key');
  CheckEqualsStr('s3pPLMBiTxaQ9kYGzzhZRbK+xOo=', WebSocketAcceptKey(' dGhlIHNhbXBsZSBub25jZQ== '), 'key with spaces');
end;

{ Random maps: the same seed gives the same bytes, the map loads, every
  room is reachable on the grid and the exit by walking the player hull,
  and the entities stand in open space }
procedure TestRandomMap;
const
  Seeds: array[0..4] of LongWord = (1, 7, 42, 1234, 99999);
var
  SeedIdx, I, D, Head, Steps: Integer;
  Seed: LongWord;
  Donor, A, B, LitA, LitB: TMemoryStream;
  InfoA, InfoB: TRandomMapInfo;
  Bsp: TQuakeBsp;
  Ent, ExitEnt, Start: TQuakeEntity;
  CName: String;
  Hull, Contents: Integer;
  T: TQuakeTrace;
  Queue: array of TVector3;
  Seen: specialize TDictionary<Int64, Boolean>;
  P, Up, Moved, Down: TVector3;
  ExitReached: Boolean;
  FirstBytes: TBytes;
const
  DX: array[0..3] of Single = (32, -32, 0, 0);
  DY: array[0..3] of Single = (0, 0, 32, -32);

  function Key(const V: TVector3): Int64;
  begin
    Result := (Int64(Round(V.X / 16) + 10000) shl 32) or (Int64(Round(V.Y / 16) + 10000) shl 16) or
      (Round(V.Z / 8) + 10000);
  end;

begin
  StartTest('Random maps');
  Donor := Pak.GetStream('maps/start.bsp');
  Seen := specialize TDictionary<Int64, Boolean>.Create;
  try
    Check(Donor <> nil, 'the shareware start.bsp gives the textures');
    for SeedIdx := 0 to High(Seeds) do
    begin
      Seed := Seeds[SeedIdx];
      A := BuildRandomMap(Seed, Donor, LitA, InfoA);
      B := BuildRandomMap(Seed, Donor, LitB, InfoB);
      try
        Check((A.Size = B.Size) and CompareMem(A.Memory, B.Memory, A.Size),
          Format('seed %d: the same bytes twice', [Seed]));
        Check((LitA.Size = LitB.Size) and CompareMem(LitA.Memory, LitB.Memory, LitA.Size),
          Format('seed %d: the same .lit twice', [Seed]));
        Check(InfoA.Rooms >= 3, Format('seed %d: %d rooms', [Seed, InfoA.Rooms]));
        CheckEquals(InfoA.Rooms, InfoA.ReachableRooms, Format('seed %d: rooms reachable on the grid', [Seed]));
        Check(InfoA.Monsters > 0, Format('seed %d: monsters', [Seed]));
        Check(InfoA.Faces > 50, Format('seed %d: %d faces', [Seed, InfoA.Faces]));
        if SeedIdx = 0 then
        begin
          SetLength(FirstBytes, A.Size);
          Move(A.Memory^, FirstBytes[0], A.Size);
        end else
          Check((A.Size <> Length(FirstBytes)) or not CompareMem(A.Memory, @FirstBytes[0], A.Size),
            Format('seed %d differs from seed %d', [Seed, Seeds[0]]));
      finally
        A.Free;
        B.Free;
        LitA.Free;
        LitB.Free;
      end;

      { Through the pak, like a warp or a changelevel }
      Check(Pak.FileExists('maps/' + RandomMapName(Seed) + '.bsp'), Format('seed %d: in the pak', [Seed]));
      Bsp := TQuakeBsp.Create;
      try
        Check(Bsp.LoadFromPak('maps/' + RandomMapName(Seed) + '.bsp'), Format('seed %d: loads', [Seed]));
        Check(Bsp.LitData <> nil, Format('seed %d: colored lightmaps', [Seed]));
        CheckEquals(2, Bsp.ModelCount, Format('seed %d: the world and the exit trigger', [Seed]));
        Start := Bsp.FindEntity('info_player_start');
        ExitEnt := Bsp.FindEntity('trigger_changelevel');
        Check((Start <> nil) and (ExitEnt <> nil), Format('seed %d: a start and an exit', [Seed]));
        if (Start = nil) or (ExitEnt = nil) or (Bsp.ModelCount < 2) then
          Continue;
        CheckEqualsStr(RandomMapName(Seed + 1), ExitEnt.GetField('map'), 'the exit leads to the next seed');
        CheckEqualsStr('*1', ExitEnt.Model, 'the exit is model 1');

        { The player stands on the floor at the start }
        Check(Bsp.HullPointContents(1, Bsp.Models[0].HeadNodes[1], Start.Origin) = CONTENTS_EMPTY,
          Format('seed %d: the start is open for the player hull', [Seed]));
        T := Bsp.TraceHull(1, 0, TVector3.Zero, Start.Origin + Vector3(0, 0, 1), Start.Origin - Vector3(0, 0, 64));
        Check(not T.StartSolid and (T.Fraction < 1) and (Abs(T.EndPos.Z - Start.Origin.Z) < 2),
          Format('seed %d: the floor is under the start (%.1f)', [Seed, T.EndPos.Z]));
        CheckEquals(CONTENTS_SOLID, Bsp.PointContents(Vector3(5000, 0, 0)), 'far outside is solid');

        { Monsters in open space for their hull, items above the floor }
        for Ent in Bsp.Entities do
        begin
          CName := Ent.ClassName;
          if Pos('monster_', CName) = 1 then
          begin
            if (CName = 'monster_ogre') or (CName = 'monster_demon1') or (CName = 'monster_shambler') or
               (CName = 'monster_shalrath') then
              Hull := 2
            else
              Hull := 1;
            Contents := Bsp.HullPointContents(Hull, Bsp.Models[0].HeadNodes[Hull], Ent.Origin);
            Check(Contents = CONTENTS_EMPTY, Format('seed %d: %s at %s is open (%d)',
              [Seed, CName, Ent.Origin.ToString, Contents]));
          end else
          if (Pos('item_', CName) = 1) or (Pos('weapon_', CName) = 1) then
            Check(Bsp.PointContents(Ent.Origin + Vector3(16, 16, 8)) = CONTENTS_EMPTY,
              Format('seed %d: %s at %s is open', [Seed, CName, Ent.Origin.ToString]));
        end;

        { Walk the player hull from the start in 32 unit steps, stepping up
          18 units and falling down, until the exit box is reached }
        Seen.Clear;
        Queue := nil;
        SetLength(Queue, 1);
        Queue[0] := Start.Origin;
        Seen.Add(Key(Start.Origin), True);
        Head := 0;
        Steps := 0;
        ExitReached := False;
        while (Head < Length(Queue)) and not ExitReached and (Steps < 20000) do
        begin
          P := Queue[Head];
          Inc(Head);
          Inc(Steps);
          if (P.X + 16 > Bsp.Models[1].Mins.X) and (P.X - 16 < Bsp.Models[1].Maxs.X) and
             (P.Y + 16 > Bsp.Models[1].Mins.Y) and (P.Y - 16 < Bsp.Models[1].Maxs.Y) and
             (P.Z + 32 > Bsp.Models[1].Mins.Z) and (P.Z - 24 < Bsp.Models[1].Maxs.Z) then
            ExitReached := True;
          for D := 0 to 3 do
          begin
            Up := P + Vector3(0, 0, 18);
            T := Bsp.TraceHull(1, 0, TVector3.Zero, P, Up);
            Up := T.EndPos;
            T := Bsp.TraceHull(1, 0, TVector3.Zero, Up, Up + Vector3(DX[D], DY[D], 0));
            if T.Fraction < 1 then
              Continue;
            Moved := T.EndPos;
            T := Bsp.TraceHull(1, 0, TVector3.Zero, Moved, Moved - Vector3(0, 0, 80));
            if T.StartSolid or (T.Fraction >= 1) then
              Continue;
            Down := T.EndPos;
            if Seen.ContainsKey(Key(Down)) then
              Continue;
            Seen.Add(Key(Down), True);
            SetLength(Queue, Length(Queue) + 1);
            Queue[High(Queue)] := Down;
          end;
        end;
        Check(ExitReached, Format('seed %d: the exit is reached walking the player hull (%d spots)',
          [Seed, Length(Queue)]));
      finally
        Bsp.Free;
      end;
    end;

    { No textures to take: generated ones }
    A := BuildRandomMap(5, nil, LitA, InfoA);
    try
      Bsp := TQuakeBsp.Create;
      try
        Check(Bsp.LoadFromStream(A, 'maps/random5.bsp'), 'a map with generated textures loads');
        Check(Pos('rnd_', InfoA.Textures) = 1, 'generated textures: ' + InfoA.Textures);
      finally
        Bsp.Free;
      end;
    finally
      A.Free;
      LitA.Free;
    end;

    Check(ParseRandomMapName('random42', Seed) and (Seed = 42), 'random42 is seed 42');
    Check(not ParseRandomMapName('randomx', Seed), 'randomx is no random map');
    Check(not ParseRandomMapName('e1m1', Seed), 'e1m1 is no random map');
    Check(not Pak.FileExists('maps/random.bsp'), 'random.bsp without a seed does not exist');
  finally
    Seen.Free;
    Donor.Free;
  end;
end;

{ Captions: the table, the direction hint, merging repeats, the flash scale }
procedure TestCaptions;
var
  C: TQuakeCaptions;
  Lines: TStringArray;
begin
  StartTest('Captions');
  CheckEqualsStr('Ogre wakes', SoundCaption('sound/ogre/ogwake.wav'), 'a monster sight sound');
  CheckEqualsStr('Door moves', SoundCaption('sound/doors/drclos4.wav'), 'any door sound');
  CheckEqualsStr('Secret found', SoundCaption('misc/secret.wav'), 'a path without sound/');
  CheckEqualsStr('', SoundCaption('sound/weapons/guncock.wav'), 'the player''s shotgun has none');
  CheckEqualsStr('', SoundCaption('sound/player/pain1.wav'), 'the player''s pain has none');

  { The view at the origin looking along -Z (Quake +Y): +X is right }
  Check(CaptionDirection(TVector3.Zero, Vector3(0, 0, -1), Vector3(0, 0, -500)) = cdAhead, 'ahead');
  Check(CaptionDirection(TVector3.Zero, Vector3(0, 0, -1), Vector3(0, 0, 500)) = cdBehind, 'behind');
  Check(CaptionDirection(TVector3.Zero, Vector3(0, 0, -1), Vector3(500, 0, 0)) = cdRight, 'right');
  Check(CaptionDirection(TVector3.Zero, Vector3(0, 0, -1), Vector3(-500, 100, 0)) = cdLeft, 'left (height ignored)');
  Check(CaptionDirection(TVector3.Zero, Vector3(1, 0, 0), Vector3(0, 0, 500)) = cdRight,
    'looking along +X, +Z is on the right');
  Check(CaptionDirection(TVector3.Zero, Vector3(0, 0, -1), Vector3(10, 0, 20)) = cdNone, 'too close for a hint');

  C := TQuakeCaptions.Create;
  try
    C.SetListener(TVector3.Zero, Vector3(0, 0, -1));
    C.Add('sound/weapons/guncock.wav', False, TVector3.Zero);
    CheckEquals(0, C.Count, 'no caption for an uncaptioned sound');
    C.Add('sound/ogre/ogwake.wav', True, Vector3(-400, 0, 0));
    C.Add('sound/doors/doormv1.wav', True, Vector3(0, 0, -400));
    C.Add('sound/doors/drclos4.wav', True, Vector3(0, 0, -400));
    CheckEquals(2, C.Count, 'a door''s two sounds are one caption');
    Lines := C.Text.Split([LineEnding]);
    CheckEquals(2, Length(Lines), 'two lines');
    if Length(Lines) = 2 then
    begin
      CheckEqualsStr('< Ogre wakes', Lines[0], 'left hint');
      CheckEqualsStr('^ Door moves ^', Lines[1], 'ahead hint');
    end;
    C.Add('sound/items/armor1.wav', False, TVector3.Zero);
    C.Add('sound/weapons/pkup.wav', False, TVector3.Zero);
    C.Add('sound/weapons/lock4.wav', False, TVector3.Zero);
    CheckEquals(MaxCaptions, C.Count, 'at most MaxCaptions');
    Check(Pos('Ogre', C.Text) = 0, 'the oldest went first');
    C.Update(CaptionDuration + 0.1);
    CheckEquals(0, C.Count, 'captions go away');
  finally
    C.Free;
  end;

  ReducedFlashes := False;
  CheckNear(1, FlashScale, 1e-6, 'full flashes');
  ReducedFlashes := True;
  Check((FlashScale < 0.5) and (FlashLimit <= 50), 'reduced flashes');
  ReducedFlashes := False;
end;

{ Map browser: SHA-256 against the FIPS 180-2 vectors, zip paths moved by
  a release's mapping, and the bundled catalog }
procedure TestMapBrowser(const CatalogFile: String);
var
  S: AnsiString;
  P: String;
  B: TQuakeMapBrowser;
  I: Integer;
  List: specialize TArray<Integer>;
  Sorted: Boolean;
begin
  StartTest('Map browser');
  S := '';
  CheckEqualsStr('e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855', Sha256Hex(PChar(S), 0),
    'SHA-256 of nothing');
  S := 'abc';
  CheckEqualsStr('ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad', Sha256Hex(PChar(S), 3),
    'SHA-256 of abc');
  S := 'abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq';
  CheckEqualsStr('248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
    Sha256Hex(PChar(S), Length(S)), 'SHA-256 of 56 bytes (two padding blocks)');
  S := StringOfChar('a', 1000000);
  CheckEqualsStr('cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0',
    Sha256Hex(PChar(S), Length(S)), 'SHA-256 of a million a');

  Check(MapArchivePath('tofaz/>id1/maps/', 'tofaz/tofaz.bsp', P) and (P = 'maps/tofaz.bsp'), 'a folder to maps/');
  Check(MapArchivePath('>id1/maps/', 'Digs08.BSP', P) and (P = 'maps/digs08.bsp'), 'the zip root to maps/, lowercase');
  Check(MapArchivePath('tntmap01/>;tntmap01/tntmap01.txt>id1/maps/tntmap01.txt',
    'tntmap01/id1/maps/snartroom.bsp', P) and (P = 'maps/snartroom.bsp'), 'a folder holding id1/');
  Check(MapArchivePath('tntmap01/>;tntmap01/tntmap01.txt>id1/maps/tntmap01.txt', 'tntmap01/tntmap01.txt', P) and
    (P = 'maps/tntmap01.txt'), 'the longest prefix wins');
  Check(not MapArchivePath('tntmap01/>', 'tntmap01/Extra files/x.map', P), 'a path outside id1 is left out');
  Check(not MapArchivePath('xl2/>id1/maps/', 'other/x.bsp', P), 'a path no prefix matches is left out');
  Check(MapArchivePath('>quoth/', 'pak1.pak', P, 'quoth') and (P = 'pak1.pak'), 'a mod''s zip root to its directory');
  Check(MapArchivePath('qescape/>quoth/maps/', 'qescape/Escape.bsp', P, 'quoth') and (P = 'maps/escape.bsp'),
    'a map for a mod to the mod''s maps/');
  Check(not MapArchivePath('>quoth/', 'pak0.pak', P), 'a mod''s files are not in id1');

  MapCatalogOverride := CatalogFile;
  B := TQuakeMapBrowser.Create;
  try
    Check(B.Count > 1000, Format('the bundled catalog lists Quaddicted''s maps (%d)', [B.Count]));
    I := B.IndexOf('tofaz');
    Check(I >= 0, 'tofaz is in the catalog');
    if I >= 0 then
    begin
      CheckEqualsStr('85c31466dda028d264b89ce54d613dfd7383306db97dc2b94f95cfce2a8cb8dc', B[I].Sha256, 'its SHA-256');
      CheckEqualsStr('tofaz', B[I].StartMaps[0], 'its start map');
      CheckEqualsStr('tofaz/>id1/maps/', B[I].Mapping, 'its mapping');
      Check(Pos('Temple of Azathoth by YukiRaven (2017) 5.0/5', B.Describe(I)) = 1, 'its line: ' + B.Describe(I));
    end;
    I := B.IndexOf('tofaz');
    Check((I >= 0) and (B[I].GameDir = 'id1') and (Length(B[I].Needs) = 0) and not B.NeedsQuakeC(I),
      'an id1 map needs no mod');
    I := B.IndexOf('quoth2pt2full_2');
    Check((I >= 0) and (B[I].GameDir = 'quoth') and (Length(B[I].Paks) = 3) and (B[I].Paks[0] = 'pak0.pak') and
      B.NeedsQuakeC(I), 'Quoth is a mod in quoth/ with three paks');
    I := B.IndexOf('quothescape');
    Check((I >= 0) and (B[I].GameDir = 'quoth') and (Length(B[I].Needs) = 1) and
      (B[I].Needs[0] = 'quoth2pt2full_2') and (B[I].Mapping = '>quoth/maps/'), 'a Quoth map needs Quoth');
    if I >= 0 then
    begin
      Check(B.BytesToInstall(I) > B[I].Bytes, 'installing it counts the mod''s download too');
      Check(Pos('Quoth', B.NeedsText(I)) > 0, 'it names the mod it needs: ' + B.NeedsText(I));
      Check(not B.Ready(I), 'it is not ready before the downloads');
    end;
    List := B.Sorted(msRating);
    Sorted := Length(List) > 0;
    for I := 1 to High(List) do
      if B[List[I]].Rating > B[List[I - 1]].Rating then
        Sorted := False;
    Check(Sorted, 'sorted by rating, best first');
    List := B.Sorted(msNewest, 'temple of azathoth');
    Check((Length(List) >= 1) and (B[List[0]].Id = 'tofaz'), 'a filter finds a title');
  finally
    B.Free;
    MapCatalogOverride := '';
  end;
end;

{ A pak in memory with one file }
function MakeTestPak(const Path, Content: AnsiString): TMemoryStream;
var
  Name: array[0..55] of AnsiChar;
  V: LongInt;
begin
  Result := TMemoryStream.Create;
  Result.WriteBuffer(AnsiString('PACK')[1], 4);
  V := 12 + Length(Content);
  Result.WriteBuffer(V, 4);
  V := 64;
  Result.WriteBuffer(V, 4);
  Result.WriteBuffer(Content[1], Length(Content));
  FillChar(Name, SizeOf(Name), 0);
  Move(Path[1], Name[0], Length(Path));
  Result.WriteBuffer(Name, SizeOf(Name));
  V := 12;
  Result.WriteBuffer(V, 4);
  V := Length(Content);
  Result.WriteBuffer(V, 4);
  Result.Position := 0;
end;

{ Writes a zip of the files (Names[i], Datas[i]), deflated where Deflate[i] }
procedure WriteTestZip(const FileName: String; const Names: array of AnsiString;
  const Datas: array of AnsiString; const Deflate: array of Boolean);
var
  Zip, Central, PackedData: TMemoryStream;
  Z: TCompressionStream;
  I: Integer;
  Offsets: array of LongWord;
  Sizes: array of LongWord;
  Methods: array of Word;
  W: Word;
  L: LongWord;

  procedure W16(const S: TStream; const V: Word);
  begin
    S.WriteBuffer(V, 2);
  end;

  procedure W32(const S: TStream; const V: LongWord);
  begin
    S.WriteBuffer(V, 4);
  end;

begin
  Zip := TMemoryStream.Create;
  Central := TMemoryStream.Create;
  try
    SetLength(Offsets, Length(Names));
    SetLength(Sizes, Length(Names));
    SetLength(Methods, Length(Names));
    for I := 0 to High(Names) do
    begin
      PackedData := TMemoryStream.Create;
      try
        if Deflate[I] then
        begin
          Z := TCompressionStream.Create(clDefault, PackedData, True);
          try
            Z.WriteBuffer(Datas[I][1], Length(Datas[I]));
          finally
            Z.Free;
          end;
          Methods[I] := 8;
        end else
        begin
          PackedData.WriteBuffer(Datas[I][1], Length(Datas[I]));
          Methods[I] := 0;
        end;
        Offsets[I] := Zip.Position;
        Sizes[I] := PackedData.Size;
        W32(Zip, $04034b50); W16(Zip, 20); W16(Zip, 0); W16(Zip, Methods[I]); W16(Zip, 0); W16(Zip, 0);
        W32(Zip, 0); W32(Zip, Sizes[I]); W32(Zip, Length(Datas[I]));
        W16(Zip, Length(Names[I])); W16(Zip, 0);
        Zip.WriteBuffer(Names[I][1], Length(Names[I]));
        PackedData.Position := 0;
        Zip.CopyFrom(PackedData, PackedData.Size);
      finally
        PackedData.Free;
      end;
      W32(Central, $02014b50); W16(Central, 20); W16(Central, 20); W16(Central, 0); W16(Central, Methods[I]);
      W16(Central, 0); W16(Central, 0); W32(Central, 0); W32(Central, Sizes[I]); W32(Central, Length(Datas[I]));
      W16(Central, Length(Names[I])); W16(Central, 0); W16(Central, 0); W16(Central, 0); W16(Central, 0);
      W32(Central, 0); W32(Central, Offsets[I]);
      Central.WriteBuffer(Names[I][1], Length(Names[I]));
    end;
    L := Zip.Position;
    Central.Position := 0;
    Zip.CopyFrom(Central, Central.Size);
    W := Length(Names);
    W32(Zip, $06054b50); W16(Zip, 0); W16(Zip, 0); W16(Zip, W); W16(Zip, W);
    W32(Zip, Central.Size); W32(Zip, L); W16(Zip, 0);
    Zip.SaveToFile(FileName);
  finally
    Zip.Free;
    Central.Free;
  end;
end;

function PakText(const P: TQuakePak; const Path: String): AnsiString;
var
  S: TMemoryStream;
begin
  Result := '';
  S := P.GetStream(Path);
  if S = nil then
    Exit('<none>');
  try
    SetLength(Result, S.Size);
    if S.Size > 0 then
      S.ReadBuffer(Result[1], S.Size);
  finally
    S.Free;
  end;
end;

{ Archives read from disk when a file is asked for, a pak inside a zip
  (stored: in place, deflated: unpacked to a file once), unmounting }
procedure TestDiskArchives;
var
  Dir, ZipFile, Cache: String;
  P: TQuakePak;
  Inner0, Inner1: TMemoryStream;
  S0, S1, Big: AnsiString;
  Data: Pointer;
  Size: Cardinal;
begin
  StartTest('Archives on disk and unmounting');
  Dir := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'quaketests_disk' + PathDelim;
  ForceDirectories(Dir);
  ZipFile := Dir + 'test.zip';
  Cache := Dir + 'test_pak1.pak';
  DeleteFile(Cache);
  Inner0 := MakeTestPak('maps/inner0.bsp', 'INNER ZERO');
  Inner1 := MakeTestPak('maps/inner1.bsp', 'INNER ONE');
  try
    SetLength(S0, Inner0.Size);
    Inner0.ReadBuffer(S0[1], Inner0.Size);
    SetLength(S1, Inner1.Size);
    Inner1.ReadBuffer(S1[1], Inner1.Size);
  finally
    Inner0.Free;
    Inner1.Free;
  end;
  Big := DupeString('deflate me ', 500);
  WriteTestZip(ZipFile, ['readme.txt', 'progs/x.mdl', 'pak0.pak', 'pak1.pak'], ['stored text', Big, S0, S1],
    [False, True, False, True]);

  P := TQuakePak.Create;
  try
    P.AddPakStream('base', MakeTestPak('progs/x.mdl', 'BASE'));
    CheckEqualsStr('BASE', PakText(P, 'progs/x.mdl'), 'the base pak''s file');
    CheckEqualsStr('', P.VariantTag('progs/x.mdl'), 'a file of the start has no tag');
    CheckEquals(0, P.DiskArchives, 'a pak in memory');
    P.MountTag := 'm1';
    Check(P.AddPk3(ZipFile), 'the zip mounts');
    CheckEquals(1, P.DiskArchives, 'the zip is read from disk');
    CheckEqualsStr('stored text', PakText(P, 'readme.txt'), 'a stored file of the zip');
    Check(PakText(P, 'progs/x.mdl') = Big, 'a deflated file of the zip replaces the base one');
    CheckEqualsStr('m1', P.VariantTag('progs/x.mdl'), 'its tag is the mount''s');
    CheckEqualsStr('@m1/progs/x.mdl', P.VariantPath('progs/x.mdl'), 'its cache path');
    Check(PakText(P, '@m1/progs/x.mdl') = Big, 'the cache path reads the file');
    Check(P.AddPakFromArchive('m1:pak0.pak', 'pak0.pak', Dir + 'test_pak0.pak'), 'the stored pak mounts');
    Check(not FileExists(Dir + 'test_pak0.pak'), 'a stored pak is read in place, not unpacked');
    CheckEqualsStr('INNER ZERO', PakText(P, 'maps/inner0.bsp'), 'a file of the stored pak');
    Check(P.AddPakFromArchive('m1:pak1.pak', 'pak1.pak', Cache), 'the deflated pak mounts');
    Check(FileExists(Cache), 'a deflated pak is unpacked to its file');
    CheckEqualsStr('INNER ONE', PakText(P, 'maps/inner1.bsp'), 'a file of the deflated pak');
    CheckEquals(3, P.DiskArchives, 'the zip, the window into it and the unpacked pak are read from disk');
    Data := P.GetData('maps/inner0.bsp', Size);
    Check((Data <> nil) and (Size = 10) and (CompareByte(Data^, AnsiString('INNER ZERO')[1], 10) = 0),
      'GetData of a pak read from disk');
    Check(P.MemoryBytes < 1000, Format('only the base pak and that file in memory (%d bytes)', [P.MemoryBytes]));
    P.MountTag := '';
    CheckEquals(3, P.Unmount('m1'), 'the three archives unmount');
    CheckEqualsStr('BASE', PakText(P, 'progs/x.mdl'), 'the base file comes back');
    CheckEqualsStr('', P.VariantTag('progs/x.mdl'), 'with no tag');
    Check(not P.FileExists('readme.txt') and not P.FileExists('maps/inner0.bsp') and
      not P.FileExists('maps/inner1.bsp'), 'the mount''s files are gone');
    CheckEquals(0, P.DiskArchives, 'no archive read from disk is left');
    CheckEquals(0, P.Unmount('m1'), 'unmounting again does nothing');
    { Mounting again uses the unpacked pak }
    P.MountTag := 'm1';
    Check(P.AddPk3(ZipFile) and P.AddPakFromArchive('m1:pak1.pak', 'pak1.pak', Cache), 'mounted again');
    CheckEqualsStr('INNER ONE', PakText(P, 'maps/inner1.bsp'), 'the unpacked pak again');
    P.MountTag := '';
  finally
    P.Free;
  end;
  DeleteFile(Cache);
  DeleteFile(ZipFile);
end;

type
  { Accepts every client of the loopback test as edict 1 }
  TLoopbackAccept = class
    function Connect(const Client: Integer): Integer;
    function Info: String;
  end;

function TLoopbackAccept.Info: String;
begin
  Result := 'e1m1'#9'the Slipgate Complex'#9'3'#9'8'#9'coop';
end;

function TLoopbackAccept.Connect(const Client: Integer): Integer;
begin
  Result := 1;
end;

{ Loopback sockets (the web build's listen server): packets between
  sockets of this process, and a client joining a server over them }
{ LAN discovery over loopback sockets: a server on one of the queried
  ports answers, the search lists it once with what it plays }
procedure TestLanDiscovery;
var
  Server: TQuakeNetServer;
  Answer: TLoopbackAccept;
  Search: TQuakeLanDiscovery;
  I: Integer;
begin
  StartTest('LAN discovery (loopback)');
  NetLoopback := True;
  Answer := TLoopbackAccept.Create;
  Server := TQuakeNetServer.Create(DefaultNetPort + 2);
  Search := TQuakeLanDiscovery.Create;
  try
    Server.OnInfo := @Answer.Info;
    Search.Start;
    Check(Search.Searching, 'the search runs');
    for I := 1 to 20 do
    begin
      Server.Update(0.05);
      Search.Update(0.05);
    end;
    CheckEquals(1, Search.Count, 'one game found');
    if Search.Count = 1 then
    begin
      CheckEquals(DefaultNetPort + 2, Search[0].Port, 'its port');
      CheckEqualsStr('127.0.0.1', Search[0].Host, 'its host');
      CheckEqualsStr('e1m1', Search[0].Map, 'its map');
      CheckEqualsStr('the Slipgate Complex', Search[0].Title, 'its title');
      CheckEquals(3, Search[0].Players, 'its players');
      CheckEquals(8, Search[0].MaxPlayers, 'its maximum');
      CheckEqualsStr('coop', Search[0].Mode, 'its mode');
      CheckEqualsStr('127.0.0.1:26002: e1m1 (the Slipgate Complex), 3/8, coop', Search.Describe(0), 'its line');
    end;
    for I := 1 to 60 do
    begin
      Server.Update(0.05);
      Search.Update(0.05);
    end;
    Check(not Search.Searching, 'the search ends');
    CheckEquals(1, Search.Count, 'the answers to the repeated queries count once');
  finally
    Search.Free;
    Server.Free;
    Answer.Free;
    NetLoopback := False;
  end;
end;

procedure TestLoopback;
var
  A, B: TQuakeNetSocket;
  Addr: TInetSockAddr;
  Data: TNetBytes;
  Port: Word;
  Server: TQuakeNetServer;
  Client: TQuakeNetClient;
  Accept: TLoopbackAccept;
  I: Integer;
begin
  StartTest('Loopback sockets');
  A := TQuakeNetSocket.CreateLoopback(26500);
  B := TQuakeNetSocket.CreateLoopback(0);
  try
    Check(A.Valid and B.Valid, 'two loopback sockets');
    Check(TQuakeNetSocket.LoopbackListening(26500), 'the first listens on its port');
    Data := TNetBytes.Create(1, 2, 3);
    Check(B.Send(TQuakeNetSocket.LoopbackAddress(26500), Data), 'a packet to the port');
    Check(not B.Send(TQuakeNetSocket.LoopbackAddress(26501), Data), 'no socket on another port');
    Check(A.Receive(Addr, Data) and (Length(Data) = 3) and (Data[2] = 3), 'it arrives');
    Check(TQuakeNetSocket.IsLoopbackAddress(Addr, Port) and (Port >= FirstLoopbackPort),
      Format('from the sender''s port %d', [Port]));
    CheckEqualsStr(Format('127.0.0.1:%d', [Port]), TQuakeNetSocket.AddressToString(Addr), 'shown as this machine');
    Check(A.Send(Addr, Data) and B.Receive(Addr, Data), 'the answer goes back');
    Check(not A.Receive(Addr, Data), 'nothing more');
  finally
    A.Free;
    B.Free;
  end;
  Check(not TQuakeNetSocket.LoopbackListening(26500), 'a freed socket stops listening');

  NetLoopback := True;
  Accept := TLoopbackAccept.Create;
  Server := TQuakeNetServer.Create(26501);
  Client := TQuakeNetClient.Create;
  try
    Server.OnConnect := @Accept.Connect;
    Check(Server.Valid and TQuakeNetSocket.LoopbackListening(26501), 'a server on loopback');
    Check(Client.Connect('127.0.0.1', 26501), 'a client connects');
    for I := 1 to 20 do
    begin
      Client.Update(0.05);
      Server.Update(0.05);
    end;
    Check(Client.State = csConnected, 'the client is connected over the loopback');
    Check((Server.ClientCount = 1) and (Copy(Server.ClientAddress(1), 1, 10) = '127.0.0.1:'),
      'the server has it as a client of this machine: ' + Server.ClientAddress(1));
  finally
    Client.Free;
    Server.Free;
    Accept.Free;
    NetLoopback := False;
  end;
end;

{ Localization: the .po reader, the menu item rule and every translation
  against the template (every text, the same format specifiers) }
procedure TestTranslate(const LangDir: String);
const
  Sample = '# a comment' + LineEnding +
    'msgid ""' + LineEnding + 'msgstr ""' + LineEnding + '"Language: xx\n"' + LineEnding + LineEnding +
    'msgid "Options"' + LineEnding + 'msgstr "Optionen"' + LineEnding + LineEnding +
    'msgid "Say \"hi\""' + LineEnding + 'msgstr ""' + LineEnding + '"Sag \"hallo\""' + LineEnding + LineEnding +
    'msgid "Untranslated"' + LineEnding + 'msgstr ""' + LineEnding;
var
  D, Pot, Po: TTranslationDictionary;
  Header: TStringList;
  Text, Id, Code: String;
  L: TLanguageInfo;
  Missing, Wrong, I: Integer;
  Codes: TStringList;

  function ReadFile(const Name: String): String;
  var
    F: TStringList;
  begin
    F := TStringList.Create;
    try
      F.LoadFromFile(Name);
      Result := F.Text;
    finally
      F.Free;
    end;
  end;

  function Specifiers(const S: String): String;
  var
    I: Integer;
  begin
    Result := '';
    I := 1;
    while I <= Length(S) do
    begin
      if S[I] = '%' then
      begin
        Inc(I);
        while (I <= Length(S)) and (S[I] in ['0'..'9', '.', '-']) do
          Inc(I);
        if I <= Length(S) then
          Result := Result + S[I];
      end;
      Inc(I);
    end;
  end;

begin
  StartTest('Translations');
  D := TTranslationDictionary.Create;
  Header := TStringList.Create;
  try
    Check(ParsePo(Sample, D, Header) = 2, 'two translated entries (the header and an empty one left out)');
    Check(D.TryGetValue('Options', Text) and (Text = 'Optionen'), 'an entry');
    Check(D.TryGetValue('Say "hi"', Text) and (Text = 'Sag "hallo"'), 'escaped quotes and a continued msgstr');
    CheckEqualsStr('xx', Header.Values['Language'], 'the header');
  finally
    D.Free;
    Header.Free;
  end;

  Pot := TTranslationDictionary.Create;
  Po := TTranslationDictionary.Create;
  try
    { The template has no msgstr: read the msgids by giving each one }
    Text := StringReplace(ReadFile(LangDir + 'castle-quake.pot'), 'msgstr ""', 'msgstr "x"', [rfReplaceAll]);
    ParsePo(Text, Pot);
    Check(Pot.Count > 200, Format('the template lists the texts (%d)', [Pot.Count]));
    { Every language languages.txt lists ("<code> <name>" lines) }
    Codes := TStringList.Create;
    try
      Codes.Text := ReadFile(LangDir + 'languages.txt');
      for I := Codes.Count - 1 downto 0 do
        if (Trim(Codes[I]) = '') or (Trim(Codes[I])[1] = '#') then
          Codes.Delete(I)
        else
          Codes[I] := Copy(Trim(Codes[I]), 1, Pos(' ', Trim(Codes[I])) - 1);
      Check(Codes.Count >= 5, 'languages.txt lists the translations: ' + Codes.CommaText);
    for Code in Codes do
    begin
      Po.Clear;
      ParsePo(ReadFile(LangDir + Code + '.po'), Po);
      Missing := 0;
      Wrong := 0;
      for Id in Pot.Keys do
        if not Po.ContainsKey(Id) then
          Inc(Missing)
        else if Specifiers(Po[Id]) <> Specifiers(Id) then
          Inc(Wrong);
      Check((Missing = 0) and (Wrong = 0) and (Po.Count = Pot.Count),
        Format('%s.po translates all %d texts (%d missing, %d with other format specifiers, %d entries)',
        [Code, Pot.Count, Missing, Wrong, Po.Count]));
    end;
    finally
      Codes.Free;
    end;

    { The menu: whole items, "Label: value" and values in brackets }
    UseTranslation('de', ReadFile(LangDir + 'de.po'));
    CheckEqualsStr('de', CurrentLanguage, 'German in use');
    Check(Tr('Options') <> 'Options', 'a menu item translated: ' + Tr('Options'));
    CheckEqualsStr(Tr('Dynamic Shadows') + ': [' + Tr('ON') + ']', TrItem('Dynamic Shadows: [ON]'),
      'a label and its value');
    CheckEqualsStr(Tr('Field of View') + ': [90]', TrItem('Field of View: [90]'), 'a number stays');
    CheckEqualsStr(Tr('Language') + ': [' + Tr('Auto') + ': Deutsch]', TrItem('Language: [Auto: Deutsch]'),
      'a value inside brackets with a label');
    CheckEqualsStr('maps/e1m1.bsp', TrItem('maps/e1m1.bsp'), 'a map name stays');
    CheckEqualsStr('Not in the table', Tr('Not in the table'), 'an unknown text stays');
    Check(Pos('%d', Tr('KILLS: %d/%d   SECRETS: %d/%d   TIME: %02d:%02d')) > 0, 'the stats line keeps its numbers');
    UseTranslation('en', '');
    CheckEqualsStr('Options', Tr('Options'), 'English again');

    { The UI font has what the translations write: Romanian's comma-below
      letters (the engine's default font has none), Latin Extended-A }
    for Code in ['ș', 'ț', 'Ș', 'Ț', 'ă', 'Ă', 'â', 'î', 'ł', 'ő', 'ğ', 'é', 'ß'] do
      Check(Font_GameUi.Glyph(Ord(UTF8Decode(Code)[1]), False) <> nil, 'the UI font has ' + Code);
  finally
    Pot.Free;
    Po.Free;
  end;
end;

{ Savegame listing: the info the Load Game menu shows, the newest first }
procedure TestQuakeSpasmBits;
begin
  StartTest('QuakeSpasm compatibility');
  CheckEqualsStr('Hello [12]', QuakeText(#$C8#$E5#$EC#$EC#$EF' '#16#19#20#17), 'gold text and digits as plain text');
  CheckEqualsStr('a b'#10, QuakeText('a'#1'b'#10), 'symbols as spaces, the newline kept');
  CheckEquals(0, EncodeEntityAlpha(0), 'alpha 0 is the default');
  CheckEquals(255, EncodeEntityAlpha(1), 'alpha 1 is opaque');
  CheckEquals(128, EncodeEntityAlpha(0.5), 'half');
  CheckEquals(1, EncodeEntityAlpha(0.001), 'almost invisible stays apart from the default');
  CheckNear(1, DecodeEntityAlpha(0), 1e-6, 'the default draws opaque');
  CheckNear(0.5, DecodeEntityAlpha(128), 0.01, 'half again');
end;

procedure TestSprites;
var
  Spr: TQuakeSprite;
  Scene: TCastleScene;
  Switch: TSwitchNode;
begin
  StartTest('Sprites');
  Spr := SpriteManager.GetSprite('progs/s_explod.spr');
  Check(Spr <> nil, 'the explosion sprite loads');
  if Spr = nil then
    Exit;
  CheckEquals(6, Spr.FrameCount, 'six explosion frames');
  CheckEquals(SPR_VP_PARALLEL, Spr.SpriteType, 'it faces the view');
  Scene := Spr.CreateScene;
  try
    Switch := Scene.RootNode.TryFindNodeByName(TSwitchNode, 'SpriteFrames', False) as TSwitchNode;
    Check(Switch <> nil, 'the frames are in a switch');
    if Switch <> nil then
    begin
      CheckEquals(6, Switch.FdChildren.Count, 'one quad per frame');
      Spr.ApplyFrame(Scene, 3, 0);
      CheckEquals(3, Switch.WhichChoice, 'frame 3 shown');
      Spr.ApplyFrame(Scene, 99, 0);
      CheckEquals(0, Switch.WhichChoice, 'a frame out of range shows the first');
    end;
  finally
    Scene.Free;
  end;
  Check(SpriteManager.GetSprite('progs/nothing.spr') = nil, 'a missing sprite is nil');
end;

procedure TestMapRecords;
var
  Recs, Back: TMapRecords;
  News: TRecordNews;
  R: TMapRecord;
begin
  StartTest('Map records');
  Recs := TMapRecords.Create;
  Back := TMapRecords.Create;
  try
    News := Recs.Finish('E1M1', 1, 95.123, 10, 23, 2, 6);
    Check(News.First and not News.Time, 'the first run is the record');
    News := Recs.Finish('e1m1', 1, 100, 15, 23, 1, 6);
    Check(not News.Time and News.Kills and not News.Secrets, 'a slower run with more kills');
    News := Recs.Finish('e1m1', 1, 95.12, 3, 23, 6, 6);
    Check(not News.Time and News.Secrets, 'the same time in hundredths is no record');
    News := Recs.Finish('e1m1', 1, 80.5, 0, 23, 0, 6);
    Check(News.Time and not News.Kills, 'a shorter time');
    Recs.Finish('e1m1', 2, 120, 23, 23, 6, 6);
    Back.LoadFromText(Recs.SaveToText);
    CheckEquals(2, Back.Count, 'two skills of one map kept');
    Check(Back.Find('e1m1', 1, R), 'found again after saving');
    Check(SameValue(R.BestTime, 80.5, 0.001), 'the best time');
    CheckEquals(15, R.Kills, 'the most kills');
    CheckEquals(6, R.Secrets, 'the most secrets');
    CheckEquals(4, R.Runs, 'the runs');
    CheckEqualsStr('Normal: 1:20.50, kills 15/23, secrets 6/6; Hard: 2:00.00, kills 23/23, secrets 6/6',
      Back.Describe('e1m1'), 'the map list text');
    Back.Reset('e1m1');
    CheckEquals(0, Back.Count, 'reset forgets the map');
  finally
    Recs.Free;
    Back.Free;
  end;
end;

procedure TestPlayerColors;
begin
  StartTest('Player colors');
  CheckEquals(5, TranslatePlayerColor(5, $4C), 'other indices stay');
  CheckEquals(0, TranslatePlayerColor(16, 0), 'colors 0 0: the shirt row 0');
  CheckEquals(64 + 3, TranslatePlayerColor(19, $4C), 'the shirt takes row 4');
  CheckEquals(192 + 15 - 3, TranslatePlayerColor(99, $4C), 'the pants take row 12, reversed');
  CheckEquals(208 + 15, TranslatePlayerColor(16, $D0), 'row 13 of the shirt is reversed');
  CheckEquals(96, TranslatePlayerColor(96, $D6), 'pants 6: row 96');
end;

procedure TestSaveList;
var
  D: TQuakeSaveData;
  Info: TSaveGameInfo;
  Saves: TSaveGameInfoArray;
  I, A, B: Integer;
begin
  StartTest('Save list');
  CheckEqualsStr('castle-config:/save_3.sav', SaveGameUrl('3'), 'the slot URL');
  CheckEqualsStr('castle-config:/save_quick.png', SaveThumbnailUrl('../'), 'unsafe characters dropped');
  for I := 1 to 2 do
  begin
    D := TQuakeSaveData.Create;
    try
      D.SetStr('map', 'e1m' + IntToStr(I));
      D.SetStr('saved', '2026-10-2' + IntToStr(I) + ' 10:00:00');
      D.SetInt('skill', 2);
      D.SetInt('stats.health', 50 + I);
      D.SetInt('stats.kills', I);
      D.SetInt('stats.totalkills', 23);
      D.SetFloat('stats.leveltime', 61.5);
      Check(D.SaveToUrl(SaveGameUrl('unittest' + IntToStr(I))), 'a savegame is written');
    finally
      D.Free;
    end;
  end;
  Check(ReadSaveGameInfo(SaveGameUrl('unittest1'), Info), 'its info is read');
  CheckEqualsStr('unittest1', Info.Slot, 'the slot from the file name');
  CheckEqualsStr('e1m1', Info.Map, 'the map');
  CheckEquals(51, Info.Health, 'the health');
  CheckEquals(2, Info.Skill, 'the skill');
  CheckNear(61.5, Info.LevelTime, 0.01, 'the level time');
  Check(not ReadSaveGameInfo(SaveGameUrl('nosuchslot'), Info), 'no info without a file');
  Saves := ListSaveGames;
  A := -1;
  B := -1;
  for I := 0 to High(Saves) do
    if Saves[I].Slot = 'unittest1' then
      A := I
    else if Saves[I].Slot = 'unittest2' then
      B := I;
  Check((A >= 0) and (B >= 0) and (B < A), 'both are listed, the newer one first');
  DeleteFile(UriToFilenameSafe(SaveGameUrl('unittest1')));
  DeleteFile(UriToFilenameSafe(SaveGameUrl('unittest2')));
end;

{ ---------------------------------------------------------------------- }

var
  PaksDir, PakFile: String;
begin
  Checks := 0;
  Failures := 0;
  if ParamCount >= 1 then
    PaksDir := ParamStr(1)
  else
    PaksDir := '..' + PathDelim + 'data' + PathDelim + 'paks';
  PakFile := IncludeTrailingPathDelimiter(PaksDir) + 'quake1_demo.pak';
  if not FileExists(PakFile) then
  begin
    WriteLn('Cannot find ', PakFile, ' (pass the paks directory as the first argument)');
    Halt(2);
  end;
  Pak.RegisterProtocol;
  if not Pak.AddFile(PakFile, True) then
  begin
    WriteLn('Cannot load ', PakFile);
    Halt(2);
  end;
  Palette.LoadFromPak;

  TestBspTracer;
  TestPhysicsFrameRate;
  TestPvs;
  TestProgsVm;
  TestProgsExtensions;
  TestEffectInfo;
  TestSkinContents;
  TestAreaGrid;
  TestSettingsCommands;
  TestLogWatch;
  TestConsoleCompletion;
  TestOptions;
  TestModelLight;
  TestLightStyleLerp;
  TestDecals;
  TestModelGlow;
  TestMd3;
  TestClusterSize;
  TestIqm;
  TestProgsStateRoundTrip;
  TestSaveData;
  TestDemoRoundTrip;
  TestDemoFitzQuake;
  TestDemoFogSkybox;
  TestDemoEffects;
  TestDemoLargeCoords;
  TestUIScale;
  TestBindings;
  TestWebSocket;
  TestSoundFiles;
  TestGamepad;
  TestPadGlyphs;
  TestVideo;
  TestRandomMap;
  TestCaptions;
  TestSaveList;
  TestPlayerColors;
  TestMapRecords;
  TestSprites;
  TestQuakeSpasmBits;
  TestLoopback;
  TestLanDiscovery;
  TestDiskArchives;
  TestTranslate(ExpandFileName(IncludeTrailingPathDelimiter(PaksDir) + '..' + PathDelim + 'lang') + PathDelim);
  TestMapBrowser(ExpandFileName(IncludeTrailingPathDelimiter(PaksDir) + '..' + PathDelim + 'quaddicted' +
    PathDelim + 'maps.txt'));

  WriteLn(Format('%d checks, %d failures', [Checks, Failures]));
  if Failures > 0 then
    Halt(1);
end.
