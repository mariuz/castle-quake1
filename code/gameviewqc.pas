{ Plays a level driven by its QuakeC (TQuakeQcGame): the map, the entities
  the progs move and animate, the player with mouse look and the Quake
  physics, the status bar from the player's fields. }
unit GameViewQc;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math,
  CastleVectors, CastleUIControls, CastleKeysMouse, CastleViewport, CastleTransform,
  CastleScene, CastleLog, CastleImages, CastleQuaternions, CastleWindow, CastleUtils,
  CastleCameras, CastleBehaviors, X3DNodes, CastleTimeUtils,
  GameInput, GameVideo, GameTouch,
  QuakePak, QuakeBsp, QuakeGeometry, QuakeLight, QuakeSound, QuakeHud, QuakeParticles,
  QuakeMdl, QuakeSprite, QuakeAmbient, QuakePhysics, QuakeDemo, QuakeProgs, QuakeQcGame, QuakeEffectParticles, GameEntityRenderer,
  QuakeConsole;

type
  TQcVisual = TEntityVisual;

  TViewQc = class(TCastleView)
  private
    FViewport: TCastleViewport;
    { Stuffed console commands (stuffcmd): the text up to its newline, and
      what the commands of this level set }
    FStuffBuffer: String;
    FStuffFogSet: Boolean;
    FStuffFogDensity: Single;
    FStuffFogColor: TVector3;
    FStuffLiquidAlpha: Single;
    FStuffIgnored: String;
    FNavigation: TCastleWalkNavigation;
    FGame: TQuakeQcGame;
    FGeometry: TQuakeGeometry;
    FAmbient: TQuakeAmbientSounds;
    FHud: TQuakeHud;
    FTouch: TQuakeTouchControls;
    FVisuals: array of TQcVisual;
    FAttachPending: array of Boolean;
    FStaticVisuals: array of TQcVisual;
    { Draws the entities (shared with the demo / network view) }
    FRenderer: TEntityRenderer;
    FUnderwater: TUnderwaterWarp;
    FLoadTime: TLoadTimer;
    { The developer console (the settings commands and this view's own) }
    FConsole: TQuakeConsole;
    FProfileTime: Single;   { the game time of the last CMD:profile }
    { Frame timing between two Z script actions }
    FBenchFrames: Integer;
    FBenchStart: TTimerResult;
    FBenchLongest: Single;
    FBenchStarted: Boolean;
    { Where the time of the frames between two Z actions went (seconds):
      the progs' frame, the entities, the world and the rest of Update }
    FBenchGame, FBenchEntities, FBenchWorld, FBenchUpdate: Single;
    { The world's part: its textures, lightstyles and movers; what the
      camera sees; culling the entities }
    FBenchWorldParts: array[0..2] of Single;
    { The ambient sounds; the particles; the lights (on the models, the
      level's); the HUD; and what comes before the progs' frame (the
      engine's own update of the view's children, the script, the input) }
    FBenchOther: array[0..4] of Single;
    FWeaponTransform: TCastleTransform;
    FWeapon: TQcVisual;
    FSoundPool: array[0..31] of TCastleTransform;
    FSoundPoolNext: Integer;
    FLoaded: Boolean;
    FDeathTimer: Single;
    FImpulse: Integer;
    FFireHeld: Single;
    FGod: Boolean;
    { Autotest }
    FScript: TStringList;
    FScriptIndex: Integer;
    FScriptTimer: Single;
    FShots: Integer;
    FScriptMove: TVector3;
    FScriptJump: Single;
    FQuitRequested: Boolean;
    { Demo recording }
    FRecorder: TQuakeDemoWriter;
    { The attachments written to the demo being recorded }
    FAttachRecorded: TQuakeAttachSent;
    FRecordUrl: String;
    procedure ClearLevel;
    function LoadLevel(const AMapName: String; const KeepParms: Boolean): Boolean;
    { The viewport side of a level the game holds (after LoadLevel / LoadGame) }
    procedure SetupLevel;
    procedure SaveGameSlot(const Slot: String);
    procedure LoadGameSlot(const Slot: String);
    procedure StartRecording(const Url: String);
    { Log every used edict: classname, model, origin, health (the edicts command) }
    procedure LogEdicts;
    procedure StopRecording;
    procedure RecordLevel;
    procedure RecordFrame(const Yaw, Pitch: Single);
    function ViewYawPitch(out Yaw, Pitch: Single): Boolean;
    { Draw only the entities and brush models in the camera's PVS }
    procedure CullVisuals;
    procedure AttachVisuals;
    procedure ApplyStuffed;
    procedure LogDrawnEntities;
    { The script's CMD: in QuakeC mode: effect <name> [count] (an
      effectinfo.txt effect 64 units in front of the camera), r_effectinfo }
    procedure RunQcCommand(const Line: String);
    procedure HandleConsoleCommand(const Cmd, Args: String);
    { effectinfo.txt's underwater / notunderwater }
    function PointInLiquid(const QuakePos: TVector3): Boolean;
    procedure RunStuffedCommand(const Command: String);
    procedure UpdateWeapon;
    procedure UpdateHudStats(const SecondsPassed: Single);
    procedure BuildUserCmd(out Cmd: TQuakeUserCmd);
    procedure RunScript(const SecondsPassed: Single);
    procedure CaptureScreenshot;
    procedure SetViewAngles(const Yaw, Pitch: Single);
    { Game events }
    procedure HandleSound(const E, Channel: Integer; const Sample: String; const Volume, Attenuation: Single;
      const Origin: TVector3);
    procedure HandleCenterPrint(const E: Integer; const S: String);
    procedure HandleStuffCmd(const E: Integer; const S: String);
    procedure HandleTempEntity(const Kind: Integer; const Pos, Pos2: TVector3; const Entity: Integer);
    { The progs' pointparticles / trailparticles into the recorded demo }
    procedure HandleEffect(const Trail: Boolean; const Num, E: Integer; const A, B: TVector3; const Count: Single);
    procedure HandleDamage(const E, Armor, Blood: Integer);
    procedure HandleAmbient(const Origin: TVector3; const Sample: String; const Volume: Single);
    procedure HandleIntermission(const S: String);
    procedure HandlePrint(const S: String);
    procedure HandleMessage(const E: Integer; const Data: TBytes);
  public
    MapName: String;
    Skill: Integer;
    AutoTestPrefix, AutoTestScript: String;

    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    procedure Start; override;
    procedure Stop; override;
    procedure Update(const SecondsPassed: Single; var HandleInput: Boolean); override;
    function Press(const Event: TInputPressRelease): Boolean; override;
  end;

var
  ViewQc: TViewQc;

implementation

uses
  GameViewMenu, GameConsole, GameTranslate, GameLogWatch, QuakeModelLight, QuakeDecals;

const
  DeathRestartDelay = 3.0;

constructor TViewQc.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  FGame := TQuakeQcGame.Create;
  FGame.OnSound := @HandleSound;
  FGame.OnCenterPrint := @HandleCenterPrint;
  FGame.OnStuffCmd := @HandleStuffCmd;
  FGame.OnTempEntity := @HandleTempEntity;
  FGame.OnEffect := @HandleEffect;
  FGame.OnDamage := @HandleDamage;
  FGame.OnAmbient := @HandleAmbient;
  FGame.OnIntermission := @HandleIntermission;
  FGame.OnPrint := @HandlePrint;
  FGame.OnMessage := @HandleMessage;
  FAmbient := TQuakeAmbientSounds.Create;
  FScript := TStringList.Create;
  SetLength(FVisuals, MaxEdicts);
  Skill := 1;
end;

destructor TViewQc.Destroy;
begin
  ClearLevel;
  FGame.Free;
  FUnderwater.Free;
  FAmbient.Free;
  FScript.Free;
  inherited Destroy;
end;

procedure TViewQc.Start;
var
  I: Integer;
  Cmd: String;
begin
  inherited Start;
  if FViewport = nil then
  begin
    FViewport := TCastleViewport.Create(Self);
    FUnderwater := TUnderwaterWarp.Create(FViewport, 'qc');
    FViewport.FullSize := True;
    FViewport.Transparent := False;
    FViewport.BackgroundColor := Vector4(0.02, 0.02, 0.03, 1.0);
    FViewport.Camera.Name := 'camera';
    FViewport.Camera.ProjectionNear := 1.0;
    ApplyVideoSettings(FViewport);
    InsertFront(FViewport);

    FNavigation := TCastleWalkNavigation.Create(Self);
    FNavigation.MoveSpeed := 0;
    FNavigation.Gravity := False;
    FNavigation.HeadBobbing := 0;
    FNavigation.MouseLook := True;
    FViewport.InsertFront(FNavigation);

    FWeaponTransform := TCastleTransform.Create(Self);
    FWeaponTransform.Name := 'view_weapon';
    FWeaponTransform.Rotation := Vector4(0, 1, 0, Pi / 2);
    FViewport.Camera.Add(FWeaponTransform);

    for I := 0 to High(FSoundPool) do
    begin
      FSoundPool[I] := TCastleTransform.Create(Self);
      FSoundPool[I].Name := 'sound_pool_' + IntToStr(I);
      FViewport.Items.Add(FSoundPool[I]);
    end;
  end;
  if FHud = nil then
  begin
    FHud := TQuakeHud.Create(Self);
    InsertFront(FHud);
  end;
  if FTouch = nil then
  begin
    FTouch := TQuakeTouchControls.Create(Self);
    InsertFront(FTouch);
  end;
  FHud.StopIntermission;
  Particles.SetParent(FViewport.Items);
  FreeAndNil(FRenderer);
  FRenderer := TEntityRenderer.Create(FViewport.Items, 'edict');
  if EffectParticles = nil then
    EffectParticles := TQuakeEffectParticles.Create;
  EffectParticles.OnPointInLiquid := @PointInLiquid;

  FScript.Clear;
  FScriptIndex := 0;
  FScriptTimer := 0;
  FShots := 0;
  FScriptMove := TVector3.Zero;
  FScriptJump := 0;
  FQuitRequested := False;
  for Cmd in AutoTestScript.Split([',']) do
    if Trim(Cmd) <> '' then
      FScript.Add(Trim(Cmd));
  FNavigation.MouseLook := AutoTestPrefix = '';
  if FConsole = nil then
  begin
    FConsole := TQuakeConsole.Create(Self);
    FConsole.OnCommand := @HandleConsoleCommand;
    FConsole.AddCompletionNames(SettingsCommandNames);
    FConsole.AddCompletionNames(['map', 'warp', 'god', 'give', 'effect', 'profile', 'help']);
    InsertFront(FConsole);
  end;

  if MapName = '' then
    MapName := 'start';
  if not LoadLevel(MapName, False) then
    FHud.ShowMessage('Cannot load ' + MapName, 3);
end;

procedure TViewQc.Stop;
begin
  StopRecording;
  ClearLevel;
  FreeAndNil(FRenderer);
  FreeAndNil(EffectParticles);
  if Sounds <> nil then
    Sounds.StopMusic;
  if Lighting <> nil then
    Lighting.ResetStyles;
  inherited Stop;
end;

{ The entities the progs attached to another one (setattachment) go to
  the tag of its model; one that hangs on an attached one waits for it }
procedure TViewQc.AttachVisuals;
var
  E, Holder, TagIdx, Last: Integer;
  Changed: Boolean;
begin
  Last := Min(FGame.Progs.NumEdicts - 1, High(FVisuals));
  if Length(FAttachPending) <= Last then
    SetLength(FAttachPending, Last + 1);
  for E := 0 to Last do
    FAttachPending[E] := (E >= 2) and FGame.Progs.Attachment(E, Holder, TagIdx);
  repeat
    Changed := False;
    for E := 2 to Last do
      if FAttachPending[E] and FGame.Progs.Attachment(E, Holder, TagIdx) and
         ((Holder > Last) or not FAttachPending[Holder]) then
      begin
        FAttachPending[E] := False;
        Changed := True;
        if Holder > Last then
          FRenderer.Hide(FVisuals[E])
        else
          FRenderer.Attach(FVisuals[E], FVisuals[Holder], FGame.EntityFrame(Holder), TagIdx);
      end;
  until not Changed;
  { A ring of attachments has no place }
  for E := 2 to Last do
    if FAttachPending[E] then
      FRenderer.Hide(FVisuals[E]);
end;

procedure TViewQc.CullVisuals;
var
  I: Integer;
begin
  for I := 0 to High(FVisuals) do
    if (FVisuals[I].Transform <> nil) and FVisuals[I].Transform.Exists then
      FGeometry.CullScene(FVisuals[I].Scene);
  for I := 0 to High(FStaticVisuals) do
    if (FStaticVisuals[I].Transform <> nil) and FStaticVisuals[I].Transform.Exists then
      FGeometry.CullScene(FStaticVisuals[I].Scene);
  FGeometry.CullSubmodels;
end;

procedure TViewQc.ClearLevel;
var
  I: Integer;
begin
  { Before the first Start there is nothing to clear }
  if FRenderer = nil then
    Exit;
  for I := 0 to High(FVisuals) do
    FRenderer.FreeVisual(FVisuals[I]);
  for I := 0 to High(FStaticVisuals) do
    FRenderer.FreeVisual(FStaticVisuals[I]);
  SetLength(FStaticVisuals, 0);
  FRenderer.FreeVisual(FWeapon);
  FRenderer.ClearBeams;
  FRenderer.ClearSubmodels;
  if (FAmbient <> nil) and (Sounds <> nil) then
    FAmbient.Clear;
  if Particles <> nil then
    Particles.Clear;
  if EffectParticles <> nil then
    EffectParticles.Clear;
  if Lighting <> nil then
    Lighting.Clear;
  FreeAndNil(FGeometry);
  FLoaded := False;
end;

function TViewQc.LoadLevel(const AMapName: String; const KeepParms: Boolean): Boolean;
var
  Angles: TVector3;
begin
  Result := False;
  ClearLevel;
  { The stuffed commands of the last level are forgotten }
  FStuffBuffer := '';
  FStuffFogSet := False;
  FStuffLiquidAlpha := -1;
  { effectinfo.txt first: the level's spawn functions ask for its effects }
  FLoadTime.Start;
  if EffectParticles <> nil then
    EffectParticles.Load(FViewport.Items);
  FLoadTime.Stage('effects');
  if not FGame.LoadLevel(AMapName, Skill, KeepParms) then
    Exit;
  FLoadTime.Stage('bsp and QuakeC spawn');
  MapName := AMapName;
  SetupLevel;
  FLoadTime.Report(AMapName);
  FProfileTime := FGame.Time;
  if FGame.TakeFixAngle(Angles) then
    SetViewAngles(Angles.Y, Angles.X)
  else
    SetViewAngles(FGame.EntityAngles(1).Y, 0);
  RecordLevel;
  Result := True;
end;

procedure TViewQc.SetupLevel;
var
  World: TQuakeEntity;
  I: Integer;
begin
  ResetComponentNames;
  FGeometry := TQuakeGeometry.Create(FGame.Bsp);
  FGeometry.AddToWorld(FViewport.Items);
  FLoadTime.Stage('geometry');
  ApplyWorldFog(FViewport, FGeometry);
  { What the progs stuffed while spawning the level }
  ApplyStuffed;
  Lighting.CreateLightsFromBsp(FGame.Bsp, FViewport.Items);
  Lighting.ResetStyles;
  { The lightstyles the progs set while spawning (or the saved ones) }
  for I := 0 to 63 do
    if FGame.LightStyleValue(I) <> '' then
      Lighting.SetStyle(I, FGame.LightStyleValue(I));
  FAmbient.Setup(FGame.Bsp, FViewport.Items);
  FRenderer.SetupSubmodels(FGeometry, FGame.Bsp.ModelCount);
  FLoadTime.Stage('lights and sound');
  FDeathTimer := 0;
  FHud.StopIntermission;
  World := FGame.Bsp.FindEntity('worldspawn');
  if (World <> nil) and (World.Sounds > 0) then
    Sounds.PlayTrack(World.Sounds)
  else
    Sounds.PlayMusic('track02.ogg');
  FLoaded := True;
end;

function TViewQc.ViewYawPitch(out Yaw, Pitch: Single): Boolean;
var
  CamDir: TVector3;
begin
  Result := FViewport <> nil;
  Yaw := 0;
  Pitch := 0;
  if not Result then
    Exit;
  CamDir := FViewport.Camera.Direction;
  Yaw := RadToDeg(ArcTan2(-CamDir.Z, CamDir.X));
  Pitch := -RadToDeg(ArcSin(Clamped(CamDir.Y, -1, 1)));
end;

procedure TViewQc.SaveGameSlot(const Slot: String);
var
  Yaw, Pitch: Single;
begin
  if not FLoaded or FGame.PlayerDead then
  begin
    FHud.ShowMessage('Cannot save now', 2);
    Exit;
  end;
  ViewYawPitch(Yaw, Pitch);
  if FGame.SaveGame('castle-config:/qc_save_' + Slot + '.sav', Vector3(Pitch, Yaw, 0)) then
    FHud.ShowMessage('Game saved (' + Slot + ')', 2)
  else
    FHud.ShowMessage('Cannot save the game', 2);
end;

procedure TViewQc.LoadGameSlot(const Slot: String);
var
  Angles: TVector3;
begin
  ClearLevel;
  if not FGame.LoadGame('castle-config:/qc_save_' + Slot + '.sav', Angles) then
  begin
    FHud.ShowMessage('Cannot load slot ' + Slot, 2);
    LoadLevel(MapName, True);
    Exit;
  end;
  MapName := FGame.MapName;
  SetupLevel;
  SetViewAngles(Angles.Y, Angles.X);
  RecordLevel;
  FHud.ShowMessage('Game loaded (' + Slot + ')', 2);
end;

{ Demo recording }

procedure TViewQc.LogEdicts;
var
  E, N: Integer;
  O: TVector3;
  AlphaText: String;
begin
  N := 0;
  for E := 0 to FGame.Progs.NumEdicts - 1 do
    if not FGame.Progs.EdictFree(E) then
    begin
      O := FGame.EntityOrigin(E);
      if FGame.EntityAlpha(E) <> 0 then
        AlphaText := Format(', alpha %.2f', [FGame.EntityAlpha(E)])
      else
        AlphaText := '';
      WritelnLog('GameViewQc', 'edict %3d %-24s %-20s (%.0f %.0f %.0f) health %d%s', [E,
        FGame.Progs.FieldString(E, FGame.Progs.FClassName), FGame.EntityModel(E), O.X, O.Y, O.Z,
        Round(FGame.Progs.Field(E, FGame.Progs.FHealth)^.F), AlphaText]);
      Inc(N);
    end;
  WritelnLog('GameViewQc', '%d edicts in use of %d', [N, FGame.Progs.NumEdicts]);
end;

procedure TViewQc.StartRecording(const Url: String);
begin
  StopRecording;
  FRecorder := TQuakeDemoWriter.Create;
  FRecordUrl := Url;
  if FLoaded then
    RecordLevel;
  FHud.ShowMessage('Recording demo', 2);
end;

procedure TViewQc.StopRecording;
begin
  if FRecorder = nil then
    Exit;
  if FRecorder.SaveToUrl(FRecordUrl) then
    WritelnLog('GameViewQc', 'Demo saved to "%s"', [FRecordUrl]);
  FreeAndNil(FRecorder);
  if FHud <> nil then
    FHud.ShowMessage('Demo saved', 2);
end;

procedure TViewQc.RecordLevel;
var
  Title: String;
  World: TQuakeEntity;
  Yaw, Pitch: Single;
  HasFog: Boolean;
  FogDensity: Single;
  FogColor: TVector3;
begin
  if (FRecorder = nil) or (FGame.Bsp = nil) then
    Exit;
  Title := MapName;
  World := FGame.Bsp.FindEntity('worldspawn');
  if (World <> nil) and (World.MessageText <> '') then
    Title := World.MessageText;
  ViewYawPitch(Yaw, Pitch);
  FRecorder.BeginLevel('maps/' + MapName + '.bsp', Title, Vector3(Pitch, Yaw, 0), FGame.TotalMonsters,
    FGame.TotalSecrets, MapNeedsLargeCoords(FGame.Bsp));
  HasFog := WorldspawnFog(FGame.Bsp, FogDensity, FogColor);
  FRecorder.SetLevelEnvironment(WorldspawnSky(FGame.Bsp), HasFog, FogDensity, FogColor);
  SetLength(FAttachRecorded, 0);
end;

procedure TViewQc.RecordFrame(const Yaw, Pitch: Single);
var
  CD: TDemoClientData;
  St: TDemoEntityState;
  E: Integer;
  Changes: TQuakeAttachChanges;
begin
  if FRecorder = nil then
    Exit;
  FRecorder.BeginFrame(FGame.Time);
  CD := Default(TDemoClientData);
  CD.ViewHeight := FGame.PlayerViewOfs.Z;
  CD.Velocity := FGame.PlayerVelocity(1);
  CD.Items := FGame.PlayerItems;
  CD.OnGround := FGame.PlayerOnGround(1);
  CD.InWater := FGame.PlayerWaterLevel(1) > 0;
  CD.WeaponFrame := FGame.PlayerWeaponFrame;
  CD.Armor := FGame.PlayerArmor;
  if FGame.PlayerWeaponModel <> '' then
    CD.Weapon := FRecorder.ModelIndex(FGame.PlayerWeaponModel);
  CD.Health := FGame.PlayerHealth;
  CD.Ammo := FGame.PlayerAmmo(0);
  CD.Shells := FGame.PlayerAmmo(1);
  CD.Nails := FGame.PlayerAmmo(2);
  CD.Rockets := FGame.PlayerAmmo(3);
  CD.Cells := FGame.PlayerAmmo(4);
  CD.ActiveWeapon := Integer(FGame.PlayerWeapon);
  FRecorder.WriteClientData(CD);
  { What setattachment hung on what since the last frame }
  Changes := FGame.Progs.AttachmentChanges(FAttachRecorded);
  for E := 0 to High(Changes) do
    FRecorder.WriteAttachment(Changes[E].E, Changes[E].Holder, Changes[E].Tag);
  for E := 1 to FGame.Progs.NumEdicts - 1 do
    if FGame.EntityVisible(E) then
    begin
      St := Default(TDemoEntityState);
      St.ModelIndex := FRecorder.ModelIndex(FGame.EntityModel(E));
      St.Frame := FGame.EntityFrame(E);
      St.Skin := FGame.EntitySkin(E);
      St.Effects := FGame.EntityEffects(E);
      St.Step := FGame.EntityMoveType(E) = MOVETYPE_STEP;
      St.Alpha := EncodeEntityAlpha(FGame.EntityAlpha(E));
      St.Origin := FGame.EntityOrigin(E);
      St.Angles := FGame.EntityAngles(E);
      FRecorder.WriteEntity(E, St);
    end;
  FRecorder.EndFrame(Vector3(Pitch, Yaw, 0));
end;

procedure TViewQc.HandlePrint(const S: String);
begin
  if FRecorder <> nil then
    FRecorder.WritePrint(S);
end;

procedure TViewQc.HandleMessage(const E: Integer; const Data: TBytes);
begin
  if Length(Data) = 0 then
    Exit;
  { svc_cdtrack: track, loop track (the finale switches to track 3) }
  if (Data[0] = 32) and (Length(Data) >= 2) then
    Sounds.PlayTrack(Data[1]);
  if FRecorder = nil then
    Exit;
  case Data[0] of
    27: FRecorder.WriteKilledMonster;
    28: FRecorder.WriteFoundSecret;
  end;
end;

procedure TViewQc.SetViewAngles(const Yaw, Pitch: Single);
var
  Dir: TVector3;
  P, Bob: Single;
begin
  { Quake angles: yaw 0 along +X, pitch > 0 looks down }
  P := EnsureRange(Pitch, -89, 89);
  Dir := Vector3(Cos(DegToRad(Yaw)) * Cos(DegToRad(P)), Sin(DegToRad(Yaw)) * Cos(DegToRad(P)), -Sin(DegToRad(P)));
  { V_CalcBob: the eye and, forward, the weapon }
  Bob := CalcViewBob(FGame.Time, FGame.Phys.Velocity);
  FViewport.Camera.SetWorldView(QuakeToCge(FGame.Phys.Origin + FGame.PlayerViewOfs + Vector3(0, 0, Bob)),
    QuakeToCge(Dir), Vector3(0, 1, 0));
  FWeaponTransform.Translation := Vector3(0, 0, -Bob * 0.4);
end;

{ Events }

procedure TViewQc.HandleSound(const E, Channel: Integer; const Sample: String; const Volume, Attenuation: Single;
  const Origin: TVector3);
var
  T: TCastleTransform;
begin
  if FRecorder <> nil then
    FRecorder.WriteSound(E, Channel, FRecorder.SoundIndex(Sample), Volume, Attenuation, Origin);
  if (E = 1) or (Attenuation = 0) then
    Sounds.Play(Sample, Volume)
  else
  begin
    T := FSoundPool[FSoundPoolNext];
    FSoundPoolNext := (FSoundPoolNext + 1) mod Length(FSoundPool);
    T.Translation := QuakeToCge(Origin);
    Sounds.PlayAt(Sample, T, Volume);
  end;
end;

procedure TViewQc.HandleCenterPrint(const E: Integer; const S: String);
begin
  if FRecorder <> nil then
    FRecorder.WriteCenterPrint(S);
  FHud.ShowMessage(StringReplace(S, #10, LineEnding, [rfReplaceAll]), 2.5);
end;

procedure TViewQc.HandleConsoleCommand(const Cmd, Args: String);
begin
  RunQcCommand(Trim(Cmd + ' ' + Args));
end;

procedure TViewQc.RunQcCommand(const Line: String);

  { To the console (when it is open) and the log }
  procedure Say(const S: String);
  begin
    WritelnLog('GameViewQc', '%s', [S]);
    if FConsole <> nil then
      FConsole.Print(S);
  end;

var
  Parts, Lines: TStringArray;
  Reply, Cmd, Args, HelpLine, TagName: String;
  Num, N, TagNum: Integer;
  Org: TVector3;
  Total: Int64;
  HelpLines: TStringList;
begin
  Parts := Trim(Line).Split([' '], TStringSplitOptions.ExcludeEmpty);
  if Length(Parts) = 0 then
    Exit;
  Cmd := LowerCase(Parts[0]);
  Args := Trim(Copy(Trim(Line), Length(Parts[0]) + 1, MaxInt));
  { The settings commands of every view (fov, r_lerpmove, r_effectinfo...) }
  if RunSettingsCommand(Cmd, Args, Reply) then
  begin
    if FConsole <> nil then
      FConsole.Print(Reply);
  end else
  if (Cmd = 'map') or (Cmd = 'warp') then
  begin
    if Args = '' then
      Say('Usage: map <mapname>')
    else if not Pak.FileExists('maps/' + Args + '.bsp') then
      Say(Format('No maps/%s.bsp', [Args]))
    else if LoadLevel(Args, False) then
    begin
      Say(Format('Map "%s" loaded in QuakeC mode', [Args]));
      if FConsole <> nil then
        FConsole.Close;
    end else
      Say(Format('Cannot load map "%s"', [Args]));
  end else
  if Cmd = 'god' then
  begin
    FGod := not FGod;
    Say('God mode ' + BoolToStr(FGod, 'on', 'off'));
  end else
  if Cmd = 'give' then
  begin
    { The progs' own cheat: all weapons, ammo and keys }
    FImpulse := 9;
    Say('Impulse 9: all weapons, ammo and keys');
  end else
  if (Cmd = 'effect') and (Length(Parts) > 1) and (EffectParticles <> nil) then
  begin
    Num := EffectParticles.Info.EffectNum(Parts[1]);
    Org := CgeToQuake(FViewport.Camera.Translation + FViewport.Camera.Direction * 64);
    if Length(Parts) > 2 then
      N := EffectParticles.Spawn(Num, Org, TVector3.Zero, StrToFloatDef(Parts[2], 1))
    else
      N := EffectParticles.Spawn(Num, Org, TVector3.Zero, 1);
    { Into a demo being recorded, like the progs' pointparticles }
    if Length(Parts) > 2 then
      HandleEffect(False, Num, 0, Org, TVector3.Zero, StrToFloatDef(Parts[2], 1))
    else
      HandleEffect(False, Num, 0, Org, TVector3.Zero, 1);
    Say(Format('Effect "%s" (%d): %d particles at %.0f %.0f %.0f', [Parts[1], Num, N, Org.X, Org.Y, Org.Z]));
  end else
  if (Cmd = 'attach') and (Length(Parts) > 2) then
  begin
    { What a mod's setattachment does, by hand }
    if Length(Parts) > 3 then
      TagName := Parts[3]
    else
      TagName := '';
    if FGame.AttachByClass(Parts[1], Parts[2], TagName, N, Num, TagNum) then
      Say(Format('Attached %s (edict %d) to %s (edict %d), tag "%s" (%d)',
        [Parts[1], N, Parts[2], Num, TagName, TagNum]))
    else
      Say(Format('No %s and %s to attach', [Parts[1], Parts[2]]));
  end else
  if Cmd = 'profile' then
  begin
    { Where the progs spend their statements since the last profile }
    Lines := FGame.Progs.ProfileReport(10, Total);
    Say(Format('Profile: %d QuakeC statements in %.1f s (%.0f a frame at 72 fps)',
      [Total, FGame.Time - FProfileTime, Total / Max((FGame.Time - FProfileTime) * 72, 1)]));
    for N := 0 to High(Lines) do
      Say('Profile: ' + Lines[N]);
    FProfileTime := FGame.Time;
  end else
  if Cmd = 'help' then
  begin
    Say(Tr('Commands:'));
    Say(Tr('  map <name>, god, give - Another map, god mode, all weapons (QuakeC mode)'));
    Say(Tr('  profile, effect <name> [count] - QuakeC statements per function, a mod''s particle effect'));
    Say(Tr('  attach <class> <class> [tag] - Put an entity on a tag of another one''s model (QuakeC mode)'));
    HelpLines := TStringList.Create;
    try
      SettingsCommandHelp(HelpLines);
      for HelpLine in HelpLines do
        Say(HelpLine);
    finally
      HelpLines.Free;
    end;
  end else
    Say(Format('Command not run in QuakeC mode: %s', [Line]));
end;

function TViewQc.PointInLiquid(const QuakePos: TVector3): Boolean;
var
  C: Integer;
begin
  if (FGame = nil) or (FGame.Bsp = nil) then
    Exit(False);
  C := FGame.Bsp.PointContents(QuakePos);
  Result := (C <= CONTENTS_WATER) and (C >= CONTENTS_LAVA);
end;

procedure TViewQc.LogDrawnEntities;
var
  I, Models, Sprites, Translucent, Gliding: Integer;
begin
  { What the entities look like (QuakeSpasm features): drawn models,
    sprites and the translucent ones among them }
  Models := 0;
  Sprites := 0;
  Translucent := 0;
  Gliding := 0;
  for I := 0 to High(FVisuals) do
    if (FVisuals[I].Transform <> nil) and FVisuals[I].Transform.Exists then
    begin
      if LowerCase(ExtractFileExt(FVisuals[I].Model)) = '.spr' then
        Inc(Sprites)
      else
        Inc(Models);
      if (FVisuals[I].Alpha > 0) and (FVisuals[I].Alpha < 1) then
        Inc(Translucent);
      { r_lerpmove: still between two of its steps }
      if FVisuals[I].MoveValid and (FGame.Time - FVisuals[I].MoveStart < ModelLerpTime) and
        not TVector3.PerfectlyEquals(FVisuals[I].MoveFrom, FVisuals[I].MoveTo) then
        Inc(Gliding);
    end;
  WritelnLog('GameViewQc', 'Entities drawn: %d models, %d sprites, %d translucent, %d gliding',
    [Models, Sprites, Translucent, Gliding]);
  if FGame.TraceCount > 0 then
    WritelnLog('GameViewQc', 'Entity traces: %d, %.1f entities tested each of %d edicts',
      [FGame.TraceCount, FGame.TraceTested / FGame.TraceCount, FGame.Progs.NumEdicts]);
  WritelnLog('GameViewQc', 'Entity models: %d shown, %d looked up by name', [FRenderer.Shown, FRenderer.Lookups]);
  if (EffectParticles <> nil) and (EffectParticles.Calls > 0) then
    WritelnLog('GameViewQc', 'Effect particles: %d drawn, %d made by %d effect calls, %d lights, %d hits of the world, ' +
      '%d kept out of walls',
      [EffectParticles.Count, EffectParticles.Spawned, EffectParticles.Calls, EffectParticles.Lights,
      EffectParticles.Bounces, EffectParticles.KeptOut]);
end;

procedure TViewQc.ApplyStuffed;
begin
  if FGeometry = nil then
    Exit;
  if FStuffFogSet then
    SetViewportFog(FViewport, FStuffFogDensity, FStuffFogColor);
  if FStuffLiquidAlpha >= 0 then
    FGeometry.LiquidAlpha := FStuffLiquidAlpha;
end;

procedure TViewQc.RunStuffedCommand(const Command: String);
var
  Parts: TStringArray;
  CmdName: String;
  Fmt: TFormatSettings;
begin
  Parts := Trim(Command).Split([' ', #9], TStringSplitOptions.ExcludeEmpty);
  if Length(Parts) = 0 then
    Exit;
  CmdName := LowerCase(Parts[0]);
  Fmt := DefaultFormatSettings;
  Fmt.DecimalSeparator := '.';
  if CmdName = 'bf' then
    FHud.BonusFlash
  else
  if CmdName = 'v_cshift' then
  begin
    { The screen's tint out of liquids, for the mods' effects (QuakeSpasm's
      cshift_empty): v_cshift r g b percent, all 0 none }
    if Length(Parts) >= 5 then
      FHud.SetEmptyShift(StrToFloatDef(Parts[1], 0, Fmt), StrToFloatDef(Parts[2], 0, Fmt),
        StrToFloatDef(Parts[3], 0, Fmt), StrToFloatDef(Parts[4], 0, Fmt))
    else
      FHud.SetEmptyShift(0, 0, 0, 0);
  end else
  if CmdName = 'fog' then
  begin
    { fog <density> keeps the color it had }
    if not FStuffFogSet and not WorldspawnFog(FGame.Bsp, FStuffFogDensity, FStuffFogColor) then
    begin
      FStuffFogDensity := 0;
      FStuffFogColor := Vector3(0.3, 0.3, 0.3);
    end;
    if ParseFogCommand(Parts, FStuffFogDensity, FStuffFogColor) then
    begin
      FStuffFogSet := True;
      WritelnLog('GameViewQc', 'Stuffed fog: density %s, color %s', [FormatFloat('0.####', FStuffFogDensity),
        FStuffFogColor.ToString]);
      ApplyStuffed;
    end;
  end else
  if ((CmdName = 'r_wateralpha') or (CmdName = 'r_lavaalpha') or (CmdName = 'r_slimealpha') or (CmdName = 'r_telealpha')) and
     (Length(Parts) >= 2) then
  begin
    { The liquids' opacity (Arcane Dimensions sends its water_alpha key
      as r_wateralpha); the liquids are one material here }
    if CmdName = 'r_wateralpha' then
    begin
      FStuffLiquidAlpha := EnsureRange(StrToFloatDef(Parts[1], 1, Fmt), 0, 1);
      WritelnLog('GameViewQc', 'Stuffed r_wateralpha %s', [FormatFloat('0.##', FStuffLiquidAlpha)]);
      ApplyStuffed;
    end;
  end else
  if Pos(' ' + CmdName + ' ', FStuffIgnored + ' ') = 0 then
  begin
    { Logged once per command name }
    FStuffIgnored := FStuffIgnored + ' ' + CmdName;
    WritelnLog('GameViewQc', 'Stuffed command not run: ' + Trim(Command));
  end;
end;

procedure TViewQc.HandleStuffCmd(const E: Integer; const S: String);
var
  P: Integer;
  Line, Command: String;
begin
  { Only the player's (client 1) console, like the local client of Quake }
  if E > 1 then
    Exit;
  { The progs send a command in pieces (stuffcmd "fog ", a number...):
    whole lines run, like the console's command buffer }
  FStuffBuffer := FStuffBuffer + S;
  P := Pos(#10, FStuffBuffer);
  while P > 0 do
  begin
    Line := Copy(FStuffBuffer, 1, P - 1);
    Delete(FStuffBuffer, 1, P);
    for Command in Line.Split([';']) do
      RunStuffedCommand(Command);
    P := Pos(#10, FStuffBuffer);
  end;
  if Length(FStuffBuffer) > 4096 then
    FStuffBuffer := '';
end;

procedure TViewQc.HandleDamage(const E, Armor, Blood: Integer);
begin
  if FRecorder <> nil then
    FRecorder.WriteDamage(Armor, Blood, FGame.Phys.Origin);
  FHud.DamageFlash(Armor, Blood);
end;

procedure TViewQc.HandleAmbient(const Origin: TVector3; const Sample: String; const Volume: Single);
begin
  FAmbient.AddStatic(FViewport.Items, QuakeToCge(Origin), Sample, Volume);
end;

procedure TViewQc.HandleIntermission(const S: String);
begin
  if FRecorder <> nil then
    FRecorder.WriteIntermission;
  if S <> '' then
    FHud.ShowMessage(StringReplace(S, #10, LineEnding, [rfReplaceAll]), 120)
  else
    FHud.StartIntermission(FGame.Bsp.FindEntity('worldspawn').MessageText, FGame.Time - 1,
      FGame.KilledMonsters, FGame.TotalMonsters, FGame.FoundSecrets, FGame.TotalSecrets);
  FHud.IntermissionReady := True;
  Sounds.PlayMusic('track03.ogg');
end;

procedure TViewQc.HandleTempEntity(const Kind: Integer; const Pos, Pos2: TVector3; const Entity: Integer);
begin
  if FRecorder <> nil then
  begin
    if Kind in [5, 6, 9, 13] then
      FRecorder.WriteBeam(Kind, Entity, Pos, Pos2)
    else
      FRecorder.WriteTempEntity(Kind, Pos);
  end;
  FRenderer.TempEntity(Kind, Pos, Pos2);
end;

procedure TViewQc.HandleEffect(const Trail: Boolean; const Num, E: Integer; const A, B: TVector3;
  const Count: Single);
begin
  if FRecorder = nil then
    Exit;
  if Trail then
    FRecorder.WriteTrailParticles(Num, E, A, B)
  else
    FRecorder.WritePointParticles(Num, A, B, Max(1, Round(Count)));
end;

{ Rendering }

procedure TViewQc.UpdateWeapon;
var
  Model: String;
  Mdl: TQuakeMdl;
  Frame: Integer;
begin
  Model := FGame.PlayerWeaponModel;
  if (Model = '') or FGame.Intermission or FGame.PlayerDead then
  begin
    FRenderer.Hide(FWeapon);
    Exit;
  end;
  Mdl := MdlManager.GetModel(Model);
  if Mdl = nil then
  begin
    FRenderer.Hide(FWeapon);
    Exit;
  end;
  if (FWeapon.Transform = nil) or (FWeapon.Model <> Model) then
  begin
    FRenderer.FreeVisual(FWeapon);
    FWeapon.Transform := TCastleTransform.Create(nil);
    FWeapon.Transform.Name := 'weapon_model';
    FWeapon.Scene := Mdl.CreateScene(0);
    FWeapon.Scene.Name := 'weapon_model_scene';
    FWeapon.Scene.Collides := False;
    FWeapon.Transform.Add(FWeapon.Scene);
    FWeaponTransform.Add(FWeapon.Transform);
    FWeapon.Mdl := Mdl;
    FWeapon.Model := Model;
    FWeapon.Frame := -1;
  end;
  FWeapon.Transform.Exists := ShowWeapon;
  Frame := FGame.PlayerWeaponFrame;
  if FWeapon.Frame <> Frame then
  begin
    FWeapon.Frame := Frame;
    Mdl.ApplyFrame(FWeapon.Scene, EnsureRange(Frame, 0, Max(0, Mdl.FrameCount - 1)));
  end;
end;

procedure TViewQc.UpdateHudStats(const SecondsPassed: Single);
const
  WeaponItems: array[1..8] of Cardinal = (IT_AXE, IT_SHOTGUN, IT_SUPER_SHOTGUN, IT_NAILGUN,
    IT_SUPER_NAILGUN, IT_GRENADE_LAUNCHER, IT_ROCKET_LAUNCHER, IT_LIGHTNING);
var
  S: TQuakePlayerStats;
  Items: Cardinal;
  I, C: Integer;
begin
  S := Default(TQuakePlayerStats);
  Items := FGame.PlayerItems;
  S.Health := FGame.PlayerHealth;
  S.Armor := FGame.PlayerArmor;
  if (Items and IT_ARMOR3) <> 0 then
    S.ArmorType := 3
  else if (Items and IT_ARMOR2) <> 0 then
    S.ArmorType := 2
  else if (Items and IT_ARMOR1) <> 0 then
    S.ArmorType := 1;
  S.Ammo := FGame.PlayerAmmo(0);
  S.Shells := FGame.PlayerAmmo(1);
  S.Nails := FGame.PlayerAmmo(2);
  S.Rockets := FGame.PlayerAmmo(3);
  S.Cells := FGame.PlayerAmmo(4);
  S.MaxShells := 100;
  S.MaxNails := 200;
  S.MaxRockets := 100;
  S.MaxCells := 100;
  for I := 1 to 8 do
  begin
    if (Items and WeaponItems[I]) <> 0 then
      S.WeaponMask := S.WeaponMask or (1 shl I);
    if FGame.PlayerWeapon = WeaponItems[I] then
      S.CurrentWeapon := I;
  end;
  if (Items and IT_KEY1) <> 0 then
    S.Keys := S.Keys or 1;
  if (Items and IT_KEY2) <> 0 then
    S.Keys := S.Keys or 2;
  if (Items and IT_SUIT) <> 0 then
    S.BiosuitTime := 1;
  S.Kills := FGame.KilledMonsters;
  S.TotalKills := FGame.TotalMonsters;
  S.Secrets := FGame.FoundSecrets;
  S.TotalSecrets := FGame.TotalSecrets;
  S.LevelTime := Math.Max(0.0, FGame.Time - 1);
  S.AirLeft := 12;
  C := FGame.Bsp.PointContentsCge(FViewport.Camera.Translation);
  FHud.SetContents(C);
  S.Underwater := (C = CONTENTS_WATER) or (C = CONTENTS_SLIME) or (C = CONTENTS_LAVA);
  Sounds.SetUnderwater(S.Underwater);
  FUnderwater.Update(S.Underwater, SecondsPassed);
  FHud.Update(SecondsPassed, S);
end;

{ Input }

procedure TViewQc.BuildUserCmd(out Cmd: TQuakeUserCmd);
var
  PadForward, PadSide: Single;
begin
  FillChar(Cmd, SizeOf(Cmd), 0);
  if (AutoTestPrefix = '') and not FConsole.IsOpen then
  begin
    if BindingHeld(qbForward, Container) then
      Cmd.ForwardMove := Cmd.ForwardMove + ClForwardSpeed;
    if BindingHeld(qbBackward, Container) then
      Cmd.ForwardMove := Cmd.ForwardMove - ClBackSpeed;
    if BindingHeld(qbStrafeRight, Container) then
      Cmd.SideMove := Cmd.SideMove + ClSideSpeed;
    if BindingHeld(qbStrafeLeft, Container) then
      Cmd.SideMove := Cmd.SideMove - ClSideSpeed;
    GamepadMove(PadForward, PadSide);
    Cmd.ForwardMove := Cmd.ForwardMove + PadForward * ClForwardSpeed;
    Cmd.SideMove := Cmd.SideMove + PadSide * ClSideSpeed;
    if BindingHeld(qbWalk, Container) then
    begin
      Cmd.ForwardMove := Cmd.ForwardMove * 0.5;
      Cmd.SideMove := Cmd.SideMove * 0.5;
    end;
    Cmd.Jump := BindingHeld(qbJump, Container);
  end;
  Cmd.ForwardMove := Cmd.ForwardMove + FScriptMove.X * ClForwardSpeed;
  Cmd.SideMove := Cmd.SideMove + FScriptMove.Y * ClSideSpeed;
  Cmd.UpMove := Cmd.UpMove + FScriptMove.Z * ClUpSpeed;
  if FScriptJump > 0 then
    Cmd.Jump := True;
end;

procedure TViewQc.CaptureScreenshot;
var
  OutPath: String;
  Img: TCastleImage;
begin
  Inc(FShots);
  OutPath := AutoTestPrefix + '_' + IntToStr(FShots) + '.png';
  try
    Img := Container.SaveScreen;
    if Img <> nil then
    begin
      { The browser has no files: the screenshot only logs }
      {$ifndef WASI}
      SaveImage(Img, OutPath);
      {$endif}
      Img.Free;
      WritelnLog('GameViewQc', 'Saved screenshot to "%s" (health %d, kills %d/%d, edicts %d)',
        [OutPath, FGame.PlayerHealth, FGame.KilledMonsters, FGame.TotalMonsters, FGame.Progs.NumEdicts]);
      LogDrawnEntities;
    end;
  except
    on E: Exception do
      WritelnWarning('GameViewQc', 'Failed to save screenshot "%s": %s', [OutPath, E.Message]);
  end;
end;

procedure TViewQc.RunScript(const SecondsPassed: Single);
var
  Cmd, Action, Param: String;
  P: Integer;
  Parts: TStringArray;
  CamDir: TVector3;
  Yaw, Pitch: Single;
begin
  while FScriptIndex < FScript.Count do
  begin
    Cmd := FScript[FScriptIndex];
    P := Pos(':', Cmd);
    if P > 0 then
    begin
      Action := UpperCase(Copy(Cmd, 1, P - 1));
      Param := Copy(Cmd, P + 1, MaxInt);
    end else
    begin
      Action := UpperCase(Cmd);
      Param := '';
    end;
    CamDir := FViewport.Camera.Direction;
    Yaw := RadToDeg(ArcTan2(-CamDir.Z, CamDir.X));
    Pitch := -RadToDeg(ArcSin(Clamped(CamDir.Y, -1, 1)));
    if Action = 'W' then
    begin
      FScriptTimer := FScriptTimer + SecondsPassed;
      if FScriptTimer < StrToFloatDef(Param, 1.0) then
        Exit;
      FScriptTimer := 0;
    end else
    if Action = 'WL' then
    begin
      { Wait for a log line with this text }
      if ScriptWaitsForLog(Param, SecondsPassed, FScriptTimer) then
        Exit;
    end else
    if Action = 'S' then
      CaptureScreenshot
    else if Action = 'X' then
      FFireHeld := 0.05
    else if Action = 'F' then
      FFireHeld := StrToFloatDef(Param, 1.0)
    else if Action = 'C' then
      FImpulse := StrToIntDef(Param, 2)
    else if Action = 'K' then
      FImpulse := 9
    else if Action = 'Y' then
      FGod := not FGod
    else if Action = 'Z' then
    begin
      { Log the frame times since the previous Z (in the play view's
        format, with the edicts of the progs), then start counting again }
      if FBenchStarted and (FBenchFrames > 0) and (FGeometry <> nil) then
        WritelnLog('GameViewQc', 'Frames: %d in %.2f s, %.2f ms average, %.2f ms longest, culling %s, leaf %d, ' +
          'clusters %d/%d, shapes %d/%d, entities %d/%d, edicts %d, faces %d/%d',
          [FBenchFrames, FBenchStart.ElapsedTime, 1000 * FBenchStart.ElapsedTime / FBenchFrames,
           1000 * FBenchLongest, BoolToStr(WorldPvsCulling, 'on', 'off'), FGeometry.CameraLeaf,
           FGeometry.VisibleClusters, FGeometry.ClusterCount, FGeometry.VisibleShapes, FGeometry.ShapeCount,
           FGeometry.VisibleEntities, FGeometry.EntityCount, FGame.Progs.NumEdicts,
           FGeometry.VisibleFaces, FGeometry.FaceCount]);
      if FBenchStarted and (FBenchFrames > 0) then
        WritelnLog('GameViewQc', 'Frame parts: update %.1f ms a frame (progs %.1f, entities %.1f, world %.1f: ' +
          'animation %.1f, visibility %.1f, culling %.1f), the rest is drawing',
          [1000 * FBenchUpdate / FBenchFrames, 1000 * FBenchGame / FBenchFrames,
           1000 * FBenchEntities / FBenchFrames, 1000 * FBenchWorld / FBenchFrames,
           1000 * FBenchWorldParts[0] / FBenchFrames, 1000 * FBenchWorldParts[1] / FBenchFrames,
           1000 * FBenchWorldParts[2] / FBenchFrames]);
      if FBenchStarted and (FBenchFrames > 0) then
        WritelnLog('GameViewQc', 'Frame parts: ambient sounds %.1f, particles %.1f, lights %.1f, HUD %.1f, ' +
          'before the progs %.1f ms a frame',
          [1000 * FBenchOther[0] / FBenchFrames, 1000 * FBenchOther[1] / FBenchFrames,
           1000 * FBenchOther[2] / FBenchFrames, 1000 * FBenchOther[3] / FBenchFrames,
           1000 * FBenchOther[4] / FBenchFrames]);
      if FGeometry <> nil then
        WritelnLog('GameViewQc', 'Lightstyles: %d sends to %d lightmap shaders since the level loaded, ' +
          '%d waits of brush entities out of view, %d sends of dynamic lights',
          [FGeometry.StyleSends, FGeometry.LightmapSetCount, FGeometry.StyleWaits, FGeometry.DLightSends]);
      if FBenchStarted and (FBenchFrames > 0) and (FGeometry <> nil) then
        WritelnLog('GameViewQc', 'World animation: %s', [FGeometry.UpdatePartsText(FBenchFrames)])
      else
      if FGeometry <> nil then
        FGeometry.UpdatePartsText(1); { counted from here }
      if FGeometry <> nil then
        if FGame.Progs.HasAttachments then
          WritelnLog('GameViewQc', 'Attachments: %d entities put on a tag of another one since the start',
            [FRenderer.Attached]);
        WritelnLog('GameViewQc', 'Animated textures: %d changes of a texture node, %d waits out of view since the ' +
          'level loaded', [FGeometry.AnimChanged, FGeometry.AnimWaited]);
      for P := 0 to High(FBenchOther) do
        FBenchOther[P] := 0;
      FBenchWorldParts[0] := 0;
      FBenchWorldParts[1] := 0;
      FBenchWorldParts[2] := 0;
      FBenchGame := 0;
      FBenchEntities := 0;
      FBenchWorld := 0;
      FBenchUpdate := 0;
      FBenchFrames := 0;
      FBenchLongest := 0;
      FBenchStart := Timer;
      FBenchStarted := True;
    end
    else if Action = 'A' then
      SetViewAngles(StrToFloatDef(Param, 0), Pitch)
    else if Action = 'T' then
      SetViewAngles(Yaw + StrToFloatDef(Param, 0), Pitch)
    else if Action = 'P' then
      SetViewAngles(Yaw, -StrToFloatDef(Param, 0))
    else if Action = 'G' then
    begin
      Parts := Param.Split([';']);
      if Length(Parts) = 3 then
      begin
        FGame.Phys.Teleport(CgeToQuake(Vector3(StrToFloatDef(Parts[0], 0), StrToFloatDef(Parts[1], 0),
          StrToFloatDef(Parts[2], 0))) - FGame.PlayerViewOfs);
        FGame.Progs.SetFieldVector(1, FGame.Progs.FOrigin, FGame.Phys.Origin);
      end;
    end else
    if Action = 'V' then
    begin
      Parts := Param.Split([';']);
      FScriptMove := TVector3.Zero;
      for P := 0 to Min(High(Parts), 2) do
        FScriptMove.Data[P] := StrToFloatDef(Parts[P], 0);
    end else
    if Action = 'J' then
      FScriptJump := 0.1
    else if Action = 'I' then
      LogSceneTree(FViewport.Items, 'GameViewQc')
    else if Action = 'E' then
      LogEdicts
    else if Action = 'CMD' then
      RunQcCommand(Param)
    else if (Action = 'TAB') and (FConsole <> nil) then
      FConsole.Complete(Param)
    else if Action = 'O' then
      SaveGameSlot(Param)
    else if Action = 'L' then
      LoadGameSlot(Param)
    else if Action = 'R' then
    begin
      if Param = '' then
        StopRecording
      else
        StartRecording('castle-config:/' + Param + '.dem');
    end
    else if Action = 'Q' then
    begin
      FQuitRequested := True;
      Application.Terminate;
      Exit;
    end;
    Inc(FScriptIndex);
  end;
end;

procedure TViewQc.Update(const SecondsPassed: Single; var HandleInput: Boolean);
var
  Cmd: TQuakeUserCmd;
  CamDir, Angles, DrawOrigin, DrawAngles: TVector3;
  Yaw, Pitch: Single;
  E, I: Integer;
  Fire: Boolean;
  Flags: Integer;
  T0, T1, T2, T3, TStart: TTimerResult;
begin
  TStart := Timer;
  inherited Update(SecondsPassed, HandleInput);
  ApplyVideoSettings(FViewport);
  if FQuitRequested or not FLoaded then
    Exit;
  Inc(FBenchFrames);
  FBenchLongest := Max(FBenchLongest, SecondsPassed);
  if FScript.Count > 0 then
    RunScript(SecondsPassed);

  { The touch controls; their menu button goes back to the menu like Escape }
  FTouch.UpdateShown(True);
  { The mouse is free while the console is open }
  FNavigation.MouseLook := (AutoTestPrefix = '') and not TouchControlsWanted and not FConsole.IsOpen;
  if FTouch.MenuRequested then
  begin
    Container.View := ViewMenu;
    Exit;
  end;

  { Input }
  BuildUserCmd(Cmd);
  FScriptJump := Math.Max(0.0, FScriptJump - SecondsPassed);
  Fire := (FFireHeld > 0) or ((AutoTestPrefix = '') and not FConsole.IsOpen and BindingHeld(qbFire, Container));
  UpdateGamepad;
  if AutoTestPrefix = '' then
  begin
    GamepadTurnCamera(FViewport.Camera, SecondsPassed);
    if GamepadJustPressed(GamepadNextWeapon) then
      FImpulse := 10;
    if GamepadJustPressed(GamepadPrevWeapon) then
      FImpulse := 12;
  end;
  FFireHeld := Math.Max(0.0, FFireHeld - SecondsPassed);
  if FGod then
  begin
    Flags := Round(FGame.Progs.Field(1, FGame.Progs.FFlags)^.F);
    FGame.Progs.Field(1, FGame.Progs.FFlags)^.F := Flags or FL_GODMODE;
  end;

  CamDir := FViewport.Camera.Direction;
  Yaw := RadToDeg(ArcTan2(-CamDir.Z, CamDir.X));
  Pitch := -RadToDeg(ArcSin(Clamped(CamDir.Y, -1, 1)));

  { The frame of the progs }
  T0 := Timer;
  FBenchOther[4] := FBenchOther[4] + TimerSeconds(T0, TStart);
  FGame.Frame(Cmd, Yaw, Pitch, Min(SecondsPassed, 0.1), Fire, FImpulse);
  FBenchGame := FBenchGame + TimerSeconds(Timer, T0);
  FImpulse := 0;
  if FGame.TakeFixAngle(Angles) then
  begin
    Yaw := Angles.Y;
    Pitch := Angles.X;
  end;
  SetViewAngles(Yaw, Pitch);
  RecordFrame(Yaw, Pitch);

  { Level change and death }
  if FGame.LevelChange <> '' then
  begin
    if not LoadLevel(FGame.LevelChange, True) then
      FHud.ShowMessage('Cannot load ' + FGame.LevelChange, 3);
    Exit;
  end;
  if FGame.PlayerDead then
  begin
    FDeathTimer := FDeathTimer + SecondsPassed;
    if FDeathTimer >= DeathRestartDelay then
    begin
      LoadLevel(MapName, True);
      Exit;
    end;
  end;

  { Entities }
  T0 := Timer;
  for I := 0 to High(FRenderer.SubmodelUsed) do
    FRenderer.SubmodelUsed[I] := False;
  for E := 2 to FGame.Progs.NumEdicts - 1 do
    if FGame.EntityVisible(E) then
    begin
      FRenderer.LerpMove(FVisuals[E], FGame.EntityOrigin(E), FGame.EntityAngles(E),
        FGame.EntityMoveType(E) = MOVETYPE_STEP, FGame.Time, DrawOrigin, DrawAngles);
      FRenderer.Show(FVisuals[E], FGame.EntityModel(E), DrawOrigin, DrawAngles,
        FGame.EntityFrame(E), FGame.EntitySkin(E), FGame.EntityEffects(E), 0, FGame.Time, SecondsPassed);
      FRenderer.ApplyAlpha(FVisuals[E], FGame.EntityAlpha(E));
    end else
      FRenderer.Hide(FVisuals[E]);
  for E := FGame.Progs.NumEdicts to High(FVisuals) do
    FRenderer.Hide(FVisuals[E]);
  FRenderer.FinishSubmodels;
  if FGame.Progs.HasAttachments then
    AttachVisuals;
  if (FGame.PlayerEffects and EF_MUZZLEFLASH) <> 0 then
    Lighting.TriggerMuzzleFlash(FViewport.Camera.Translation + FViewport.Camera.Direction * 20, 2.5);

  if Length(FStaticVisuals) < FGame.StaticCount then
    SetLength(FStaticVisuals, FGame.StaticCount);
  for I := 0 to FGame.StaticCount - 1 do
    FRenderer.Show(FStaticVisuals[I], FGame.Static(I).Model, FGame.Static(I).Origin, FGame.Static(I).Angles,
      FGame.Static(I).Frame, FGame.Static(I).Skin, 0, 0, FGame.Time, SecondsPassed);

  UpdateWeapon;
  FRenderer.UpdateBeams(SecondsPassed);
  FBenchEntities := FBenchEntities + TimerSeconds(Timer, T0);

  T0 := Timer;
  FGeometry.Update(SecondsPassed, FViewport.Camera.Translation);
  T1 := Timer;
  FGeometry.UpdateVisibility(FViewport.Camera.Translation);
  T2 := Timer;
  CullVisuals;
  FBenchWorld := FBenchWorld + TimerSeconds(Timer, T0);
  FBenchWorldParts[0] := FBenchWorldParts[0] + TimerSeconds(T1, T0);
  FBenchWorldParts[1] := FBenchWorldParts[1] + TimerSeconds(T2, T1);
  FBenchWorldParts[2] := FBenchWorldParts[2] + TimerSeconds(Timer, T2);
  T0 := Timer;
  FAmbient.Update(SecondsPassed, FViewport.Camera.Translation);
  T1 := Timer;
  Particles.Update(SecondsPassed);
  if EffectParticles <> nil then
  begin
    EffectParticles.WorldBsp := FGame.Bsp;
    EffectParticles.Update(SecondsPassed,
      TVector3.CrossProduct(FViewport.Camera.Direction, FViewport.Camera.Up).Normalize,
      FViewport.Camera.Up.Normalize);
  end;
  T2 := Timer;
  { Before the lights age: a flash made this frame shows even in a long frame }
  UpdateModelLights(FGame.Bsp, SecondsPassed);
  Decals.WorldBsp := FGame.Bsp;
  Lighting.Update(SecondsPassed, FViewport.Camera.Translation);
  T3 := Timer;
  UpdateHudStats(SecondsPassed);
  FBenchOther[0] := FBenchOther[0] + TimerSeconds(T1, T0);
  FBenchOther[1] := FBenchOther[1] + TimerSeconds(T2, T1);
  FBenchOther[2] := FBenchOther[2] + TimerSeconds(T3, T2);
  FBenchOther[3] := FBenchOther[3] + TimerSeconds(Timer, T3);
  FBenchUpdate := FBenchUpdate + TimerSeconds(Timer, TStart);
end;

function TViewQc.Press(const Event: TInputPressRelease): Boolean;
var
  I: Integer;
begin
  Result := inherited Press(Event);
  if Result then
    Exit;
  { The console takes the keys while it is open }
  if (FConsole <> nil) and FConsole.IsOpen then
    Exit(FConsole.Press(Event));
  if (FConsole <> nil) and (BindingEvent(qbConsole, Event) or (Event.KeyString = '~') or (Event.KeyString = '`')) then
  begin
    FConsole.Toggle;
    WritelnLog('GameViewQc', 'Console %s', [BoolToStr(FConsole.IsOpen, 'opened', 'closed')]);
    Exit(True);
  end;
  if Event.IsKey(keyEscape) then
  begin
    Container.View := ViewMenu;
    Exit(True);
  end;
  for I := 1 to 8 do
    if BindingEvent(TQuakeBinding(Ord(qbWeapon1) + I - 1), Event) then
    begin
      FImpulse := I;
      Exit(True);
    end;
  if BindingEvent(qbNextWeapon, Event) then
  begin
    FImpulse := 10;
    Exit(True);
  end;
  if BindingEvent(qbPrevWeapon, Event) then
  begin
    FImpulse := 12;
    Exit(True);
  end;
  { Scourge of Armagon: 9 the laser cannon, 0 the Mjolnir (its impulses) }
  if (GameDir = 'hipnotic') and Event.IsKey('9') then
  begin
    FImpulse := 225;
    Exit(True);
  end;
  if (GameDir = 'hipnotic') and Event.IsKey('0') then
  begin
    FImpulse := 226;
    Exit(True);
  end;
  if Event.IsKey(keyF12) then
  begin
    CaptureScreenshot;
    Exit(True);
  end;
  if Event.IsKey(keyF6) then
  begin
    SaveGameSlot('quick');
    Exit(True);
  end;
  if Event.IsKey(keyF9) then
  begin
    LoadGameSlot('quick');
    Exit(True);
  end;
end;

end.
