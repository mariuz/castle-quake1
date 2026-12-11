{ A deathmatch server: the level runs in TQuakeQcGame (progs.dat with
  deathmatch 1), every network client is one of its player edicts, and
  what happens is streamed to them as NetQuake protocol 15 messages over
  TQuakeNetServer. The signon (serverinfo, lightstyles, statics) goes
  reliably; each server frame sends the time, the client's data and every
  visible entity unreliably, with the sounds and effects of the frame.
  The host plays too, through a local client of its own. }
unit QuakeServer;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Math, StrUtils, Generics.Collections,
  CastleVectors, CastleLog,
  QuakePak, QuakeBsp, QuakePhysics, QuakeProgs, QuakeQcGame, QuakeNet, QuakeBots, QuakeDemo;

type
  TQuakeServer = class
  private
    FGame: TQuakeQcGame;
    FNet: TQuakeNetServer;
    FBots: TQuakeBots;
    FMapName: String;
    FSkill: Integer;
    FEvents: array[1..MaxNetClients] of TQuakeNetMessage;    { unreliable, this frame }
    FReliable: array[1..MaxNetClients] of TQuakeNetMessage;
    FEffectsSent: Integer;
    FOut: TQuakeNetMessage;
    FLastFrags: array[1..MaxQcClients] of Integer;
    { The attachments the clients were told (svc_attachment) }
    FAttachSent: TQuakeAttachSent;
    FAttachSends: Integer;
    FPlayersJoined: Integer;  { -spawnspot: the players that connected so far }
    { A spectator's buttons of its last input (fire: the next player) }
    FSpectatorButtons: array[1..MaxNetClients] of Byte;
    { Deathmatch: the maps to play in turn (empty: the progs choose) }
    FRotation: TStringList;
    FModels, FSounds: TStringList;
    { The level's worldspawn sky and fog, sent in the signon (protocol 666) }
    FSkybox: String;
    FHasFog: Boolean;
    FFogDensity: Single;
    FFogColor: TVector3;
    { SV_CreateBaseline: each entity's state at the level start; updates
      only carry what differs from it }
    FBaselines: array of TNetEntityState;
    FPvs: TBytes;
    { Frame statistics, logged every StatsInterval seconds }
    FStatTime: Single;
    FStatFrames, FStatSent, FStatCulled, FStatDropped, FStatBytes, FStatMaxBytes: Int64;
    function EntityState(const E: Integer): TNetEntityState;
    { The player after E a spectator follows (0: none playing) }
    function NextPlayer(const E: Integer): Integer;
    procedure SpectatorFollow(const C, E: Integer);
    procedure CreateBaselines;
    procedure LogStats(const SecondsPassed: Single);
    function ClientOfEdict(const E: Integer): Integer;
    function NetModelIndex(const Model: String): Integer;
    function NetSoundIndex(const Sample: String): Integer;
    procedure ForClients(const E: Integer; const Reliable: Boolean; out First, Last: Integer);
    procedure WriteEntities(const Msg: TQuakeNetMessage; const ClientEdict: Integer; const SeeAll: Boolean);
    procedure WriteClientData(const Msg: TQuakeNetMessage; const E: Integer);
    procedure SendFrames;
    { The progs' next level (Forced: the host's map command, past the rotation) }
    procedure ChangeLevel(const AMap: String; const Forced: Boolean = False);
    { A line to every client }
    procedure PrintAll(const S: String);
    procedure BuildLists;
    { Net events }
    function HandleConnect(const C: Integer): Integer;
    procedure HandleDisconnect(const C: Integer);
    procedure HandleSignon(const C: Integer; const Msg: TQuakeNetMessage);
    { The answer to a LAN query }
    function HandleInfo: String;
    { A client's chat goes to everyone }
    procedure HandleChat(const C: Integer; const Text: String);
    { Teamplay: even the teams with the bots and tell everyone }
    procedure BalanceTeams;
    { Game events }
    procedure HandleSound(const E, Channel: Integer; const Sample: String; const Volume, Attenuation: Single;
      const Origin: TVector3);
    procedure HandlePrint(const S: String);
    procedure HandleCenterPrint(const E: Integer; const S: String);
    procedure HandleStuffCmd(const E: Integer; const S: String);
    procedure HandleLightStyle(const Style: Integer; const Value: String);
    procedure HandleParticle(const Org, Dir: TVector3; const Color, Count: Integer);
    procedure HandleMessage(const E: Integer; const Data: TBytes);
    { The progs' pointparticles / trailparticles go to every client
      (svc_pointparticles, svc_trailparticles) }
    procedure HandleEffect(const Trail: Boolean; const Num, E: Integer; const A, B: TVector3;
      const Count: Single);
  public
    { Coop: the single player rules with monsters, everyone on one side;
      otherwise deathmatch }
    constructor Create(const Port: Word; const AMapName: String; const AMaxClients: Integer;
      const ACoop: Boolean; const ASkill: Integer);
    destructor Destroy; override;
    function Valid: Boolean;
    { One server frame: the clients' input, the progs, the messages }
    procedure Update(const SecondsPassed: Single);
    { Deathmatch bots: fake clients that play with the others; how many
      joined (a slot is kept free for the host) }
    function AddBots(const N: Integer; const ASkill: Integer = 1): Integer;
    { The listen server's host console (the host's own view runs it; OwnEdict
      is the host's player, who cannot be kicked): status, kick <name or
      number>, map <name>, fraglimit <n>, timelimit <minutes>, teamplay <n>,
      addbot [n]. The answer for the host; the changes are printed to every
      client }
    function HostCommand(const Line: String; const OwnEdict: Integer): String;
    property Bots: TQuakeBots read FBots;
    property Game: TQuakeQcGame read FGame;
    property Net: TQuakeNetServer read FNet;
    property MapName: String read FMapName;
  public
    { Split-screen: the clients on this machine draw one world for all the
      local players, so they get every entity (no PVS culling) }
    SplitScreen: Boolean;
  end;

var
  { The listen server of this process, when hosting }
  ListenServer: TQuakeServer;

var
  { Deathmatch rules of a hosted game (-fraglimit, -timelimit in minutes,
    -maps a,b,c): the progs end a level at a limit, the next one is the
    map after the current one in the rotation }
  ServerFragLimit: Single = 0;
  ServerTimeLimit: Single = 0;
  { -teamplay N: the progs' teamplay rules in a hosted deathmatch }
  ServerTeamPlay: Integer = 0;
  ServerMapRotation: String = '';
  { -spawnspot N (tests): the players that connect (not the bots) start at
    the map's deathmatch spawn spots N, N + 1... in the order they join }
  ServerSpawnSpot: Integer = -1;

implementation

const
  svc_damage = 19;
  svc_temp_entity = 23;
  svc_particle = 18;
  STAT_TOTALSECRETS = 11;
  STAT_TOTALMONSTERS = 12;
  STAT_SECRETS = 13;
  STAT_MONSTERS = 14;
  MaxFrameBytes = 7000;
  StatsInterval = 10;

constructor TQuakeServer.Create(const Port: Word; const AMapName: String; const AMaxClients: Integer;
  const ACoop: Boolean; const ASkill: Integer);
var
  I: Integer;
begin
  inherited Create;
  FMapName := AMapName;
  FSkill := EnsureRange(ASkill, 0, 3);
  FModels := TStringList.Create;
  FSounds := TStringList.Create;
  FOut := TQuakeNetMessage.Create;
  for I := 1 to MaxNetClients do
  begin
    FEvents[I] := TQuakeNetMessage.Create;
    FReliable[I] := TQuakeNetMessage.Create;
  end;
  FGame := TQuakeQcGame.Create;
  FBots := TQuakeBots.Create(FGame);
  FGame.MaxClients := EnsureRange(AMaxClients, 1, Min(MaxQcClients, MaxNetClients));
  FRotation := TStringList.Create;
  if ACoop then
  begin
    FGame.Deathmatch := 0;
    FGame.Coop := 1;
  end else
  begin
    FGame.Deathmatch := 1;
    FGame.Coop := 0;
    FGame.FragLimit := ServerFragLimit;
    FGame.TimeLimit := ServerTimeLimit;
    FGame.TeamPlay := ServerTeamPlay;
    FRotation.CommaText := LowerCase(ServerMapRotation);
  end;
  FGame.OnSound := @HandleSound;
  FGame.OnPrint := @HandlePrint;
  FGame.OnCenterPrint := @HandleCenterPrint;
  FGame.OnStuffCmd := @HandleStuffCmd;
  FGame.OnLightStyle := @HandleLightStyle;
  FGame.OnParticle := @HandleParticle;
  FGame.OnMessage := @HandleMessage;
  FGame.OnEffect := @HandleEffect;
  { The host's view gets the effects as a client, like the others }
  FGame.EffectsLocal := False;
  FNet := TQuakeNetServer.Create(Port);
  FNet.OnConnect := @HandleConnect;
  FNet.OnDisconnect := @HandleDisconnect;
  FNet.OnSignon := @HandleSignon;
  FNet.OnInfo := @HandleInfo;
  FNet.OnChat := @HandleChat;
  if not FGame.LoadLevel(AMapName, FSkill, False) then
    WritelnWarning('QuakeServer', 'Cannot load the level "%s"', [AMapName]);
  BuildLists;
  if FNet.Valid then
    WritelnLog('QuakeServer', 'Hosting "%s" on port %d for %d players (%s, skill %d)',
      [AMapName, Port, FGame.MaxClients, BoolToStr(ACoop, 'coop', 'deathmatch'), FSkill]);
  if FNet.Valid and not ACoop and ((FGame.FragLimit > 0) or (FGame.TimeLimit > 0) or (FRotation.Count > 0) or
     (FGame.TeamPlay > 0)) then
    WritelnLog('QuakeServer', 'Rules: fraglimit %s, timelimit %s minutes, maps %s, teamplay %d',
      [FormatFloat('0.##', FGame.FragLimit), FormatFloat('0.##', FGame.TimeLimit),
      IfThen(FRotation.Count > 0, FRotation.CommaText, '(the progs choose)'), FGame.TeamPlay]);
end;

destructor TQuakeServer.Destroy;
var
  I: Integer;
begin
  if FNet <> nil then
    FNet.Shutdown;
  FNet.Free;
  FBots.Free;
  FGame.Free;
  for I := 1 to MaxNetClients do
  begin
    FEvents[I].Free;
    FReliable[I].Free;
  end;
  FOut.Free;
  FModels.Free;
  FSounds.Free;
  FRotation.Free;
  inherited Destroy;
end;

function TQuakeServer.Valid: Boolean;
begin
  Result := (FNet <> nil) and FNet.Valid and (FGame.Bsp <> nil);
end;

procedure TQuakeServer.BuildLists;
var
  I: Integer;

  { An entity of the level is translucent (FitzQuake's alpha field) }
  function UsesAlpha: Boolean;
  var
    E: Integer;
  begin
    for E := 1 to FGame.Progs.NumEdicts - 1 do
      if not FGame.Progs.EdictFree(E) and (FGame.EntityAlpha(E) <> 0) then
        Exit(True);
    Result := False;
  end;

begin
  { The protocol's model 1 is the map; the progs' precache list follows,
    so a progs modelindex is one more on the wire }
  FModels.Clear;
  FModels.Add('maps/' + FMapName + '.bsp');
  for I := 0 to FGame.Progs.PrecachedModels.Count - 1 do
    FModels.Add(FGame.Progs.PrecachedModels[I]);
  FSounds.Clear;
  for I := 0 to FGame.Progs.PrecachedSounds.Count - 1 do
    FSounds.Add(FGame.Progs.PrecachedSounds[I]);
  { More than 255 models or sounds need FitzQuake's 16-bit indexes; its
    svc_skybox and svc_fog carry the level's sky and fog }
  FSkybox := WorldspawnSky(FGame.Bsp);
  FHasFog := WorldspawnFog(FGame.Bsp, FFogDensity, FFogColor);
  { A map beyond 16-bit coordinates needs RMQ's float coordinates }
  if (NetForceProtocol = 999) or MapNeedsLargeCoords(FGame.Bsp) then
    NetGameProtocol := 999
  else
  if (NetForceProtocol = 666) or (FModels.Count > 255) or (FSounds.Count > 255) or (FSkybox <> '') or FHasFog or
     UsesAlpha then
    NetGameProtocol := 666
  else
    NetGameProtocol := 15;
  FGame.LargeCoordMessages := NetGameProtocol = 999;
  WritelnLog('QuakeServer', 'Level "%s": %d models, %d sounds, protocol %d',
    [FMapName, FModels.Count, FSounds.Count, NetGameProtocol]);
  CreateBaselines;
end;

function TQuakeServer.EntityState(const E: Integer): TNetEntityState;
begin
  Result := Default(TNetEntityState);
  Result.ModelIndex := NetModelIndex(FGame.EntityModel(E));
  if NetGameProtocol <> 15 then
    Result.Frame := FGame.EntityFrame(E) and $FFFF
  else
    Result.Frame := FGame.EntityFrame(E) and 255;
  Result.Skin := FGame.EntitySkin(E) and 255;
  { A player's colormap picks its colors on the clients }
  if (E >= 1) and (E <= FGame.MaxClients) then
    Result.ColorMap := FGame.EntityColorMap(E) and 255;
  Result.Effects := FGame.EntityEffects(E) and 255;
  Result.Step := FGame.EntityMoveType(E) = MOVETYPE_STEP;
  if NetGameProtocol <> 15 then
    Result.Alpha := EncodeEntityAlpha(FGame.EntityAlpha(E));
  Result.Origin := FGame.EntityOrigin(E);
  Result.Angles := FGame.EntityAngles(E);
end;

procedure TQuakeServer.CreateBaselines;
var
  E, Count: Integer;
begin
  SetLength(FBaselines, 0);
  SetLength(FBaselines, FGame.Progs.NumEdicts);
  { A new level: no client knows an attachment }
  SetLength(FAttachSent, 0);
  Count := 0;
  for E := 1 to FGame.Progs.NumEdicts - 1 do
    if (E > FGame.MaxClients) and FGame.EntityVisible(E) then
    begin
      FBaselines[E] := EntityState(E);
      if (FBaselines[E].ModelIndex > 255) and (NetGameProtocol = 15) then
        FBaselines[E] := Default(TNetEntityState)
      else
        Inc(Count);
    end;
  WritelnLog('QuakeServer', 'Baselines for %d entities', [Count]);
end;

procedure TQuakeServer.LogStats(const SecondsPassed: Single);
begin
  FStatTime := FStatTime + SecondsPassed;
  if (FStatTime < StatsInterval) or (FStatFrames = 0) then
    Exit;
  WritelnLog('QuakeServer', 'Client frames: %d, entities per frame: %.1f sent, %.1f outside the PVS, ' +
    '%.1f dropped, %.0f bytes on average (max %d)',
    [FStatFrames, FStatSent / FStatFrames, FStatCulled / FStatFrames, FStatDropped / FStatFrames,
     FStatBytes / FStatFrames, FStatMaxBytes]);
  FStatTime := 0;
  FStatFrames := 0;
  FStatSent := 0;
  FStatCulled := 0;
  FStatDropped := 0;
  FStatBytes := 0;
  FStatMaxBytes := 0;
end;

function TQuakeServer.NetModelIndex(const Model: String): Integer;
begin
  if Model = '' then
    Exit(0);
  Result := FModels.IndexOf(Model) + 1;
end;

function TQuakeServer.NetSoundIndex(const Sample: String): Integer;
var
  S: String;
begin
  S := Sample;
  if Pos('sound/', S) = 1 then
    Delete(S, 1, 6);
  Result := FSounds.IndexOf(S) + 1;
end;

function TQuakeServer.ClientOfEdict(const E: Integer): Integer;
var
  C: Integer;
begin
  for C := 1 to MaxNetClients do
    if FNet.ClientActive(C) and (FNet.ClientEdict(C) = E) then
      Exit(C);
  Result := 0;
end;

procedure TQuakeServer.ForClients(const E: Integer; const Reliable: Boolean; out First, Last: Integer);
begin
  { The net clients a message for edict E (0: everyone) goes to }
  if E = 0 then
  begin
    First := 1;
    Last := MaxNetClients;
  end else
  begin
    First := ClientOfEdict(E);
    Last := First;
  end;
end;

{ Net events }

function TQuakeServer.NextPlayer(const E: Integer): Integer;
var
  I, N: Integer;
begin
  for I := 1 to FGame.MaxClients do
  begin
    N := (E + I - 1) mod FGame.MaxClients + 1;
    if FGame.ClientActive(N) then
      Exit(N);
  end;
  Result := 0;
end;

procedure TQuakeServer.SpectatorFollow(const C, E: Integer);
begin
  if (E = 0) or (E = FNet.ClientEdict(C)) then
    Exit;
  FNet.SetClientEdict(C, E);
  { Its view goes to that player's entity }
  FReliable[C].SetView(E);
  WritelnLog('QuakeServer', 'Spectator %d follows %d (%s)', [C, E, FGame.ClientName(E)]);
end;

{ A player's name: printable characters, no leading or trailing spaces }
function SanitizedPlayerName(const S: String): String;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(S) do
    if (S[I] >= ' ') and (S[I] <= '~') then
      Result := Result + S[I];
  Result := Trim(Copy(Result, 1, MaxPlayerName));
end;

function TQuakeServer.HandleConnect(const C: Integer): Integer;
var
  E, O: Integer;
  PName: String;
begin
  { A spectator takes no player slot: it watches the first player }
  if FNet.ClientSpectator(C) then
  begin
    FEvents[C].Clear;
    FReliable[C].Clear;
    FSpectatorButtons[C] := 0;
    Result := NextPlayer(0);
    if Result = 0 then
      Result := 1;
    Exit;
  end;
  E := FGame.FreeClientSlot;
  if E = 0 then
    Exit(0);
  PName := SanitizedPlayerName(FNet.ClientRequestedName(C));
  if PName = '' then
    PName := 'player' + IntToStr(E);
  if not FGame.ConnectClient(E, PName, FNet.ClientColors(C)) then
    Exit(0);
  if ServerSpawnSpot >= 0 then
  begin
    FGame.PlaceAtSpawnSpot(E, ServerSpawnSpot + FPlayersJoined);
    Inc(FPlayersJoined);
  end;
  FEvents[C].Clear;
  FReliable[C].Clear;
  FLastFrags[E] := 0;
  WritelnLog('QuakeServer', 'Client %d is "%s", colors %d %d', [E, PName,
    FGame.ClientColors(E) shr 4, FGame.ClientColors(E) and 15]);
  { Everyone learns the name and colors }
  for O := 1 to MaxNetClients do
    if FNet.ClientActive(O) then
    begin
      FReliable[O].UpdateName(E - 1, FGame.ClientName(E));
      FReliable[O].UpdateColors(E - 1, FGame.ClientColors(E));
    end;
  BalanceTeams;
  Result := E;
end;

procedure TQuakeServer.HandleDisconnect(const C: Integer);
var
  E, O: Integer;
begin
  E := FNet.ClientEdict(C);
  if FNet.ClientSpectator(C) then
    Exit;
  if E > 0 then
  begin
    FGame.DisconnectClient(E);
    for O := 1 to MaxNetClients do
      if FNet.ClientActive(O) and (O <> C) then
      begin
        FReliable[O].UpdateName(E - 1, '');
        FReliable[O].UpdateFrags(E - 1, 0);
        FReliable[O].UpdateColors(E - 1, 0);
      end;
    BalanceTeams;
  end;
end;

procedure TQuakeServer.BalanceTeams;
var
  E, O: Integer;
begin
  for E in FBots.BalanceTeams do
    for O := 1 to MaxNetClients do
      if FNet.ClientActive(O) then
        FReliable[O].UpdateColors(E - 1, FGame.ClientColors(E));
end;

procedure TQuakeServer.HandleChat(const C: Integer; const Text: String);
var
  Who, T: String;
  I, O: Integer;
begin
  { Plain printable text only }
  T := '';
  for I := 1 to Length(Text) do
    if (Text[I] >= ' ') and (Text[I] < #127) then
      T := T + Text[I];
  T := Trim(T);
  if T = '' then
    Exit;
  if FNet.ClientSpectator(C) then
    Who := 'spectator' + IntToStr(C)
  else
    Who := FGame.ClientName(FNet.ClientEdict(C));
  WritelnLog('QuakeServer', 'Chat: %s: %s', [Who, T]);
  for O := 1 to MaxNetClients do
    if FNet.ClientActive(O) then
      FReliable[O].Print(Who + ': ' + T + #10);
end;

function TQuakeServer.HandleInfo: String;
var
  World: TQuakeEntity;
  Title, Mode: String;
  I, Players: Integer;
begin
  Title := FMapName;
  if (FGame.Bsp <> nil) then
  begin
    World := FGame.Bsp.FindEntity('worldspawn');
    if World <> nil then
      Title := World.GetField('message', FMapName);
  end;
  { One line of plain text: no tabs or line breaks in the title }
  for I := 1 to Length(Title) do
    if Title[I] < ' ' then
      Title[I] := ' ';
  Title := Copy(Trim(Title), 1, 60);
  if FGame.Coop <> 0 then
    Mode := 'coop'
  else
    Mode := 'deathmatch';
  Players := FBots.Count;
  for I := 1 to MaxNetClients do
    if FNet.ClientActive(I) and not FNet.ClientSpectator(I) then
      Inc(Players);
  Result := Format('%s'#9'%s'#9'%d'#9'%d'#9'%s', [FMapName, Title, Players, FGame.MaxClients, Mode]);
end;

procedure TQuakeServer.HandleSignon(const C: Integer; const Msg: TQuakeNetMessage);
var
  E, I: Integer;
  St: TQcStatic;
  World: TQuakeEntity;
  LevelName: String;
begin
  E := FNet.ClientEdict(C);
  LevelName := FMapName;
  World := FGame.Bsp.FindEntity('worldspawn');
  if World <> nil then
    LevelName := World.GetField('message', FMapName);
  Msg.ServerInfo(LevelName, FModels, FSounds, FGame.MaxClients, Ord(FGame.Deathmatch <> 0));
  for I := 0 to 63 do
    if FGame.LightStyleValue(I) <> '' then
      Msg.LightStyle(I, FGame.LightStyleValue(I));
  if NetGameProtocol <> 15 then
  begin
    if FSkybox <> '' then
      Msg.Skybox(FSkybox);
    if FHasFog then
      Msg.Fog(FFogDensity, FFogColor);
  end;
  for I := 0 to FGame.StaticCount - 1 do
  begin
    St := FGame.Static(I);
    Msg.SpawnStatic(NetModelIndex(St.Model), St.Frame, St.Skin, St.Origin, St.Angles);
  end;
  for I := 1 to High(FBaselines) do
    if FBaselines[I].ModelIndex > 0 then
      Msg.SpawnBaseline(I, FBaselines[I]);
  { What hangs on what by now (setattachment) }
  for I := 1 to High(FAttachSent) do
    if FAttachSent[I].Holder > 0 then
      Msg.Attachment(I, FAttachSent[I].Holder, FAttachSent[I].Tag);
  Msg.UpdateStat(STAT_TOTALSECRETS, FGame.TotalSecrets);
  Msg.UpdateStat(STAT_TOTALMONSTERS, FGame.TotalMonsters);
  Msg.UpdateStat(STAT_SECRETS, FGame.FoundSecrets);
  Msg.UpdateStat(STAT_MONSTERS, FGame.KilledMonsters);
  Msg.SetView(E);
  { The clients group the scoreboard by teams }
  if FGame.TeamPlay > 0 then
    Msg.StuffText(Format('teamplay %d'#10, [FGame.TeamPlay]));
  Msg.SignonNum(1);
  for I := 1 to FGame.MaxClients do
    if FGame.ClientActive(I) then
    begin
      Msg.UpdateName(I - 1, FGame.ClientName(I));
      Msg.UpdateFrags(I - 1, FGame.PlayerFrags(I));
      Msg.UpdateColors(I - 1, FGame.ClientColors(I));
    end;
  Msg.SignonNum(2);
  Msg.SetAngle(FGame.EntityAngles(E));
  Msg.SignonNum(3);
  { Anything queued before the signon is for the old level }
  FReliable[C].Clear;
  FEvents[C].Clear;
end;

{ Game events }

procedure TQuakeServer.HandleSound(const E, Channel: Integer; const Sample: String; const Volume, Attenuation: Single;
  const Origin: TVector3);
var
  C, Idx: Integer;
begin
  Idx := NetSoundIndex(Sample);
  if Idx = 0 then
    Exit;
  for C := 1 to MaxNetClients do
    if FNet.ClientReady(C) then
      FEvents[C].Sound(E, Channel, Idx, Volume, Attenuation, Origin);
end;

procedure TQuakeServer.HandlePrint(const S: String);
var
  C: Integer;
begin
  for C := 1 to MaxNetClients do
    if FNet.ClientActive(C) then
      FReliable[C].Print(S);
end;

procedure TQuakeServer.HandleCenterPrint(const E: Integer; const S: String);
var
  C, First, Last: Integer;
begin
  ForClients(E, True, First, Last);
  for C := First to Last do
    if (C > 0) and FNet.ClientActive(C) then
      FReliable[C].CenterPrint(S);
end;

procedure TQuakeServer.HandleStuffCmd(const E: Integer; const S: String);
var
  C, First, Last: Integer;
begin
  ForClients(E, True, First, Last);
  for C := First to Last do
    if (C > 0) and FNet.ClientActive(C) then
      { The progs' text as it is: a command may come in pieces, its
        newline ends it on the client }
      FReliable[C].StuffText(S);
end;

procedure TQuakeServer.HandleLightStyle(const Style: Integer; const Value: String);
var
  C: Integer;
begin
  for C := 1 to MaxNetClients do
    if FNet.ClientActive(C) then
      FReliable[C].LightStyle(Style, Value);
end;

procedure TQuakeServer.HandleParticle(const Org, Dir: TVector3; const Color, Count: Integer);
var
  C: Integer;
begin
  for C := 1 to MaxNetClients do
    if FNet.ClientReady(C) then
      FEvents[C].Particle(Org, Dir, Count, Color);
end;

procedure TQuakeServer.HandleMessage(const E: Integer; const Data: TBytes);
var
  C, First, Last: Integer;
  Raw: TNetBytes;
  Unreliable: Boolean;
begin
  { The svc messages the progs wrote, forwarded as they are: effects and
    damage with the frame, the rest (intermission, finale, setangle,
    secrets and kills) reliably }
  if Length(Data) = 0 then
    Exit;
  SetLength(Raw, Length(Data));
  Move(Data[0], Raw[0], Length(Data));
  Unreliable := (Data[0] = svc_temp_entity) or (Data[0] = svc_damage) or (Data[0] = svc_particle) or
    (Data[0] = svc_pointparticles) or (Data[0] = svc_trailparticles);
  ForClients(E, not Unreliable, First, Last);
  for C := First to Last do
    if (C > 0) and FNet.ClientActive(C) then
    begin
      if Unreliable then
      begin
        if FNet.ClientReady(C) then
          FEvents[C].Append(Raw);
      end else
        FReliable[C].Append(Raw);
    end;
end;

procedure TQuakeServer.HandleEffect(const Trail: Boolean; const Num, E: Integer; const A, B: TVector3;
  const Count: Single);
var
  Raw: TBytes;

  procedure PutByte(const V: Integer);
  begin
    SetLength(Raw, Length(Raw) + 1);
    Raw[High(Raw)] := Byte(V and 255);
  end;

  procedure PutShort(const V: Integer);
  begin
    PutByte(V);
    PutByte(V shr 8);
  end;

  { A coordinate in the game's protocol: a float (999) or 13.3 fixed point }
  procedure PutVector(const V: TVector3);
  var
    I, Bits: Integer;
    F: Single;
  begin
    for I := 0 to 2 do
      if NetGameProtocol = 999 then
      begin
        F := V.Data[I];
        Bits := 0;
        Move(F, Bits, 4);
        PutShort(Bits);
        PutShort(Bits shr 16);
      end else
        PutShort(Round(V.Data[I] * 8));
  end;

begin
  Raw := nil;
  if Trail then
  begin
    PutByte(svc_trailparticles);
    PutShort(E);
    PutShort(Num);
  end else
  begin
    PutByte(svc_pointparticles);
    PutShort(Num);
  end;
  PutVector(A);
  PutVector(B);
  if not Trail then
    { A count below 1 (a chance of one particle) still sends the effect }
    PutShort(EnsureRange(Max(1, Round(Count)), 1, 32767));
  Inc(FEffectsSent);
  HandleMessage(0, Raw);
end;

{ Frames }

procedure TQuakeServer.WriteClientData(const Msg: TQuakeNetMessage; const E: Integer);
begin
  Msg.ClientData(FGame.PlayerViewOfs(E).Z, FGame.PlayerVelocity(E), FGame.PlayerItems(E),
    FGame.PlayerWeaponFrame(E), FGame.PlayerArmor(E), NetModelIndex(FGame.PlayerWeaponModel(E)),
    FGame.PlayerHealth(E), FGame.PlayerAmmo(E, 0), FGame.PlayerAmmo(E, 1), FGame.PlayerAmmo(E, 2),
    FGame.PlayerAmmo(E, 3), FGame.PlayerAmmo(E, 4), Integer(FGame.PlayerWeapon(E)));
end;

procedure TQuakeServer.WriteEntities(const Msg: TQuakeNetMessage; const ClientEdict: Integer;
  const SeeAll: Boolean);
var
  E, Seen, Holder, Tag, Depth: Integer;
  State, Baseline: TNetEntityState;
  AllVisible: Boolean;
  Mins, Maxs: TVector3;
begin
  { SV_WriteEntitiesToClient: the entities with a model whose box touches
    a leaf in the fat PVS around the client's eye (the client itself
    always), each as the difference from its baseline }
  AllVisible := SeeAll or
    not FGame.Bsp.FatPvs(FGame.EntityOrigin(ClientEdict) + FGame.PlayerViewOfs(ClientEdict), FPvs);
  for E := 1 to FGame.Progs.NumEdicts - 1 do
  begin
    if (E <= FGame.MaxClients) and not FGame.ClientActive(E) then
      Continue;
    if not FGame.EntityVisible(E) then
      Continue;
    { An attached entity is where its holder is (its own origin is
      relative to the tag) }
    Seen := E;
    Depth := 0;
    while FGame.Progs.Attachment(Seen, Holder, Tag) and (Depth < 4) do
    begin
      Seen := Holder;
      Inc(Depth);
    end;
    if (E <> ClientEdict) and (Seen <> ClientEdict) and not AllVisible and FGame.EntityBox(Seen, Mins, Maxs) and
       not FGame.Bsp.BoxInPvs(Mins - Vector3(1, 1, 1), Maxs + Vector3(1, 1, 1), FPvs) then
    begin
      Inc(FStatCulled);
      Continue;
    end;
    State := EntityState(E);
    if (State.ModelIndex <= 0) or ((State.ModelIndex > 255) and (NetGameProtocol = 15)) then
      Continue;
    if Msg.Size > MaxFrameBytes then
    begin
      Inc(FStatDropped);
      Continue;
    end;
    if E <= High(FBaselines) then
      Baseline := FBaselines[E]
    else
      Baseline := Default(TNetEntityState);
    Msg.Entity(E, State, Baseline);
    Inc(FStatSent);
  end;
end;

procedure TQuakeServer.SendFrames;
var
  C, E, I, O: Integer;
  Chunks: specialize TList<TNetBytes>;
  Changes: TQuakeAttachChanges;
begin
  { Attachments that changed (setattachment), to every client }
  Changes := FGame.Progs.AttachmentChanges(FAttachSent);
  for I := 0 to High(Changes) do
  begin
    for O := 1 to MaxNetClients do
      if FNet.ClientActive(O) then
        FReliable[O].Attachment(Changes[I].E, Changes[I].Holder, Changes[I].Tag);
    Inc(FAttachSends);
    WritelnLog('QuakeServer', 'Attachment sent: edict %d on edict %d, tag %d (%d sent)',
      [Changes[I].E, Changes[I].Holder, Changes[I].Tag, FAttachSends]);
  end;

  { Frags that changed }
  for E := 1 to FGame.MaxClients do
    if FGame.ClientActive(E) and (FGame.PlayerFrags(E) <> FLastFrags[E]) then
    begin
      FLastFrags[E] := FGame.PlayerFrags(E);
      for O := 1 to MaxNetClients do
        if FNet.ClientActive(O) then
          FReliable[O].UpdateFrags(E - 1, FLastFrags[E]);
    end;

  for C := 1 to MaxNetClients do
  begin
    if not FNet.ClientActive(C) then
    begin
      FEvents[C].Clear;
      FReliable[C].Clear;
      Continue;
    end;
    E := FNet.ClientEdict(C);
    if FNet.ClientReady(C) and (FGame.ClientActive(E) or FNet.ClientSpectator(C)) then
    begin
      FOut.Clear;
      FOut.Time(FGame.Time);
      WriteClientData(FOut, E);
      { A spectator may fly anywhere: every entity }
      WriteEntities(FOut, E, FNet.ClientSpectator(C) or
        (SplitScreen and (Copy(FNet.ClientAddress(C), 1, 4) = '127.')));
      Inc(FStatFrames);
      Inc(FStatBytes, FOut.Size);
      if FOut.Size > FStatMaxBytes then
        FStatMaxBytes := FOut.Size;
      if FOut.Size + FEvents[C].Size < MaxPacketSize - 16 then
        FOut.Append(FEvents[C].Bytes);
      FNet.SendFrame(C, FOut.Bytes);
    end;
    FEvents[C].Clear;
    if FReliable[C].Size > 0 then
    begin
      Chunks := FReliable[C].Chunks(ReliableChunkSize);
      try
        for I := 0 to Chunks.Count - 1 do
          FNet.SendReliable(C, Chunks[I]);
      finally
        Chunks.Free;
      end;
      FReliable[C].Clear;
    end;
  end;
end;

function TQuakeServer.HostCommand(const Line: String; const OwnEdict: Integer): String;
var
  Parts: TStringArray;
  Cmd, Arg, Who: String;
  E, C, N: Integer;
  V: Single;
  Fmt: TFormatSettings;

  { A client by its name (case-insensitive) or edict number; 0 when none }
  function FindPlayer(const S: String): Integer;
  var
    I: Integer;
  begin
    I := StrToIntDef(S, 0);
    if (I >= 1) and (I <= FGame.MaxClients) and FGame.ClientActive(I) then
      Exit(I);
    for I := 1 to FGame.MaxClients do
      if FGame.ClientActive(I) and SameText(FGame.ClientName(I), S) then
        Exit(I);
    Result := 0;
  end;

begin
  Parts := Trim(Line).Split([' '], TStringSplitOptions.ExcludeEmpty);
  if Length(Parts) = 0 then
    Exit('');
  Cmd := LowerCase(Parts[0]);
  if Length(Parts) > 1 then
    Arg := Trim(Copy(Trim(Line), Length(Parts[0]) + 1, MaxInt))
  else
    Arg := '';
  Fmt := DefaultFormatSettings;
  Fmt.DecimalSeparator := '.';
  if Cmd = 'status' then
  begin
    Result := Format('%s, %d players:', [FMapName, FBots.Count + FNet.ClientCount]);
    for E := 1 to FGame.MaxClients do
      if FGame.ClientActive(E) then
      begin
        C := ClientOfEdict(E);
        if C > 0 then
          Who := FNet.ClientAddress(C)
        else
          Who := 'bot';
        Result := Result + Format(' %d %s %d frags (%s);', [E, FGame.ClientName(E), FGame.PlayerFrags(E), Who]);
      end;
  end else
  if Cmd = 'kick' then
  begin
    E := FindPlayer(Arg);
    if E = 0 then
      Result := Format('No player "%s"', [Arg])
    else
    if E = OwnEdict then
      Result := 'The host cannot kick himself'
    else
    begin
      Who := FGame.ClientName(E);
      C := ClientOfEdict(E);
      if FBots.Remove(E) then
      begin
        { A bot has no connection: its client leaves the game here }
        FGame.DisconnectClient(E);
        for C := 1 to MaxNetClients do
          if FNet.ClientActive(C) then
          begin
            FReliable[C].UpdateName(E - 1, '');
            FReliable[C].UpdateFrags(E - 1, 0);
            FReliable[C].UpdateColors(E - 1, 0);
          end;
        BalanceTeams;
      end else
      if C > 0 then
        FNet.KickClient(C);
      PrintAll(Who + ' was kicked by the host');
      Result := Format('Kicked %s', [Who]);
    end;
  end else
  if Cmd = 'map' then
  begin
    if (Arg = '') or not Pak.FileExists('maps/' + LowerCase(Arg) + '.bsp') then
      Result := Format('No map "%s"', [Arg])
    else
    begin
      PrintAll('The host changes the level to ' + LowerCase(Arg));
      ChangeLevel(LowerCase(Arg), True);
      Result := Format('Level changed to %s', [FMapName]);
    end;
  end else
  if (Cmd = 'fraglimit') or (Cmd = 'timelimit') or (Cmd = 'teamplay') then
  begin
    if FGame.Deathmatch = 0 then
      Exit('Only in deathmatch');
    if Arg <> '' then
    begin
      V := Max(0, StrToFloatDef(Arg, 0, Fmt));
      if Cmd = 'fraglimit' then
        FGame.FragLimit := V
      else if Cmd = 'timelimit' then
        FGame.TimeLimit := V
      else
      begin
        FGame.TeamPlay := EnsureRange(Round(V), 0, 2);
        { The clients group the scoreboard; the bots even the new teams }
        for C := 1 to MaxNetClients do
          if FNet.ClientActive(C) then
            FReliable[C].StuffText(Format('teamplay %d'#10, [FGame.TeamPlay]));
        BalanceTeams;
      end;
      PrintAll(Format('The host sets %s to %s', [Cmd, FormatFloat('0.##', V, Fmt)]));
    end;
    if Cmd = 'fraglimit' then
      V := FGame.FragLimit
    else if Cmd = 'timelimit' then
      V := FGame.TimeLimit
    else
      V := FGame.TeamPlay;
    Result := Format('%s %s', [Cmd, FormatFloat('0.##', V, Fmt)]);
  end else
  if Cmd = 'attach' then
  begin
    { attach <class> <class> [tag]: what a mod's setattachment does, by
      hand; the clients are told with the next frame }
    if Length(Parts) < 3 then
      Exit('Usage: attach <class> <class> [tag]');
    Arg := '';
    if Length(Parts) > 3 then
      Arg := Parts[3];
    if FGame.AttachByClass(Parts[1], Parts[2], Arg, E, C, N) then
      Result := Format('Attached %s (edict %d) to %s (edict %d), tag "%s" (%d)', [Parts[1], E, Parts[2], C, Arg, N])
    else
      Result := Format('No %s and %s to attach', [Parts[1], Parts[2]]);
    WritelnLog('QuakeServer', '%s', [Result]);
  end else
  if Cmd = 'effect' then
  begin
    { effect <name> [count]: a mod's effectinfo.txt effect over the host,
      sent to every client like the progs' pointparticles }
    if Length(Parts) < 2 then
      Exit('Usage: effect <name> [count]');
    N := FGame.ParticleEffectNum(FGame.Progs, Parts[1]);
    if N = 0 then
      Exit(Format('No effect "%s" in effectinfo.txt', [Parts[1]]));
    V := 1;
    if Length(Parts) > 2 then
      V := StrToFloatDef(Parts[2], 1, Fmt);
    FGame.PointParticles(FGame.Progs, N, FGame.EntityOrigin(OwnEdict) + Vector3(0, 0, 40), TVector3.Zero, V);
    Result := Format('Effect "%s" (%d) sent, %d effect messages so far', [Parts[1], N, FEffectsSent]);
    WritelnLog('QuakeServer', '%s', [Result]);
  end else
  if Cmd = 'addbot' then
  begin
    N := AddBots(Max(1, StrToIntDef(Arg, 1)), FBots.Skill);
    PrintAll(Format('The host adds %d bots', [N]));
    Result := Format('%d bots added', [N]);
  end else
    Result := Format('Unknown host command "%s" (status, kick, map, fraglimit, timelimit, teamplay, addbot, effect)', [Cmd]);
  WritelnLog('QuakeServer', 'Host: %s: %s', [Trim(Line), Result]);
end;

procedure TQuakeServer.PrintAll(const S: String);
var
  O: Integer;
begin
  for O := 1 to MaxNetClients do
    if FNet.ClientActive(O) then
      FReliable[O].Print(S + #10);
end;

procedure TQuakeServer.ChangeLevel(const AMap: String; const Forced: Boolean);
var
  C, I: Integer;
  Map: String;
begin
  Map := AMap;
  { Deathmatch with a rotation: the map after this one, round }
  if (FRotation.Count > 0) and not Forced then
  begin
    I := FRotation.IndexOf(LowerCase(FMapName));
    Map := FRotation[(I + 1) mod FRotation.Count];
    WritelnLog('QuakeServer', 'Map rotation: "%s" after "%s" (the progs asked for "%s")', [Map, FMapName, AMap]);
  end;
  WritelnLog('QuakeServer', 'Level change to "%s"', [Map]);
  FGame.LevelChange := '';
  if not FGame.LoadLevel(Map, FSkill, True) then
  begin
    WritelnWarning('QuakeServer', 'Cannot load "%s", staying on "%s"', [Map, FMapName]);
    FGame.LoadLevel(FMapName, FSkill, True);
  end else
    FMapName := Map;
  BuildLists;
  for C := 1 to MaxNetClients do
    if FNet.ClientActive(C) then
    begin
      FLastFrags[FNet.ClientEdict(C)] := FGame.PlayerFrags(FNet.ClientEdict(C));
      FNet.Resignon(C);
    end;
end;

function TQuakeServer.AddBots(const N: Integer; const ASkill: Integer): Integer;
var
  I, E, O: Integer;
begin
  Result := 0;
  FBots.Skill := EnsureRange(ASkill, 0, 3);
  for I := 1 to N do
  begin
    { Keep a slot for the host's own client }
    if FBots.Count + 1 >= FGame.MaxClients then
      Break;
    E := FBots.Add;
    if E = 0 then
      Break;
    FLastFrags[E] := 0;
    for O := 1 to MaxNetClients do
      if FNet.ClientActive(O) then
      begin
        FReliable[O].UpdateName(E - 1, FGame.ClientName(E));
        FReliable[O].UpdateColors(E - 1, FGame.ClientColors(E));
      end;
    Inc(Result);
  end;
  BalanceTeams;
end;

procedure TQuakeServer.Update(const SecondsPassed: Single);
var
  C, E, I: Integer;
  Input: TNetInput;
  Cmd: TQuakeUserCmd;
begin
  if not Valid then
    Exit;
  FNet.Update(SecondsPassed);

  { The clients' inputs: each one moves its player for the time it lasted
    (the client predicted the same), a few per tick when they queued up }
  for C := 1 to MaxNetClients do
    if FNet.ClientReady(C) and FNet.ClientSpectator(C) then
    begin
      { A spectator's fire follows the next player; the rest is its own }
      while FNet.ClientInput(C, Input) do
      begin
        if ((Input.Buttons and nbFire) <> 0) and ((FSpectatorButtons[C] and nbFire) = 0) then
          SpectatorFollow(C, NextPlayer(FNet.ClientEdict(C)));
        FSpectatorButtons[C] := Input.Buttons;
      end;
      { The player it followed left: the next one }
      if not FGame.ClientActive(FNet.ClientEdict(C)) then
        SpectatorFollow(C, NextPlayer(FNet.ClientEdict(C)));
    end else
    if FNet.ClientReady(C) then
    begin
      E := FNet.ClientEdict(C);
      I := 0;
      while (I < 4) and FNet.ClientInput(C, Input) do
      begin
        Inc(I);
        Cmd := Default(TQuakeUserCmd);
        Cmd.ForwardMove := Input.Move.X;
        Cmd.SideMove := Input.Move.Y;
        Cmd.UpMove := Input.Move.Z;
        Cmd.Jump := (Input.Buttons and nbJump) <> 0;
        FGame.RunClientInput(E, Cmd, Input.Angles.Y, Input.Angles.X, (Input.Buttons and nbFire) <> 0,
          Input.Impulse, Min(Input.Msec, MaxInputMsec) / 1000);
      end;
    end;

  FBots.Update(SecondsPassed);
  FGame.Frame(Min(SecondsPassed, 0.1));
  if FGame.LevelChange <> '' then
    ChangeLevel(FGame.LevelChange);
  SendFrames;
  LogStats(SecondsPassed);
end;

end.
