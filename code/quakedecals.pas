{ Decals: the marks shots, explosions and blood leave on the level. Each
  is a quad laid on the surface next to where it happened (found with a
  short trace against the level), dark or red, fading out after a while;
  the oldest goes when there are too many. All in one mesh, like the
  particles. QuakeParticles makes them with its impacts, explosions and
  blood, QuakeEffectParticles for a mod's "type decal" sections. }
unit QuakeDecals;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Math,
  CastleVectors, CastleTransform, CastleScene, CastleImages, CastleRenderOptions, CastleUtils, X3DNodes,
  QuakeBsp;

const
  MaxDecals = 128;
  { A decal stays this long and fades over the last seconds of it }
  DecalLife = 40.0;
  DecalFade = 8.0;

type
  TDecalKind = (dkBullet, dkScorch, dkBlood);

  TDecal = record
    Center, Right, Up: TVector3;   { CGE coordinates; Right and Up carry the size }
    Color: TVector3;
    Alpha: Single;
    Age: Single;
    { The brush model it lies on (a door, a lift; 0: the level itself):
      Center is then relative to that model's place, Offset }
    Mover: Integer;
    Offset: TVector3;
  end;

  TDecalMover = record
    Model: Integer;
    Offset: TVector3; { Quake coordinates }
  end;

  TQuakeDecals = class
  private
    FItems: array[0..MaxDecals - 1] of TDecal;
    FCount, FNext: Integer;
    FMade, FMadeOnMovers, FMoved: Int64;
    FMovers: array of TDecalMover;
    FMoverCount: Integer;
    FMoversFresh: Boolean;
    FParent: TCastleTransform;
    FScene: TCastleScene;
    FCoord: TCoordinateNode;
    FTexCoord: TTextureCoordinateNode;
    FColor: TColorRGBANode;
    FGeom: TIndexedTriangleSetNode;
    FDirty: Boolean;
    procedure BuildScene;
    procedure Rebuild;
    { The surface of the level nearest to P within Reach (Quake
      coordinates); Down: only what is under P }
    function FindSurface(const P: TVector3; const Reach: Single; const Down: Boolean;
      out Hit, Normal: TVector3; out Mover: Integer; out MoverOffset: TVector3): Boolean;
    { Is the surface (of the level, or of the brush model Mover) right
      behind this point of a decal }
    function OnSurface(const P, Normal: TVector3; const Mover: Integer; const MoverOffset: TVector3): Boolean;
    function FindMover(const Model: Integer; out MoverOffset: TVector3): Boolean;
    procedure MoveWithMovers;
  public
    { The level the decals lie on (nil: none are made) }
    WorldBsp: TQuakeBsp;
    constructor Create;
    destructor Destroy; override;
    procedure SetParent(const AParent: TCastleTransform);
    { A mark of a kind on the surface near CgePos; False when there is
      none near enough (an explosion in the air) or decals are off }
    function Add(const Kind: TDecalKind; const CgePos: TVector3): Boolean;
    { A mark of a mod's effect: its own size, color and alpha }
    function AddCustom(const CgePos: TVector3; const Size: Single; const Color: TVector3;
      const Alpha: Single): Boolean;
    { The brush entities marks can lie on, where they are this frame: the
      view calls BeginMovers and AddMover for each one before Update. A
      mark moves with its model and goes when the model is not listed. }
    procedure BeginMovers;
    procedure AddMover(const Model: Integer; const QuakeOffset: TVector3);
    { The floor under P (Quake coordinates) within Reach: of the level or
      of a door or lift of this frame (the blob shadows) }
    function FloorBelow(const P: TVector3; const Reach: Single; out Hit, Normal: TVector3): Boolean;
    procedure Update(const SecondsPassed: Single);
    { The level goes: its decals too }
    procedure Clear;
    { Decals on the walls now, and made since the start }
    property Count: Integer read FCount;
    property Made: Int64 read FMade;
    { The ones of them made on a door or a lift }
    property MadeOnMovers: Int64 read FMadeOnMovers;
    { How many times a mark went along with its door or lift }
    property Moved: Int64 read FMoved;
  end;

var
  { r_decals: marks of shots, explosions and blood on the level }
  DecalsEnabled: Boolean = True;
  Decals: TQuakeDecals;

implementation

function QuakeToCge(const V: TVector3): TVector3;
begin
  Result := Vector3(V.X, V.Z, -V.Y);
end;

function CgeToQuake(const V: TVector3): TVector3;
begin
  Result := Vector3(V.X, -V.Z, V.Y);
end;

constructor TQuakeDecals.Create;
begin
  inherited Create;
end;

destructor TQuakeDecals.Destroy;
begin
  FreeAndNil(FScene);
  inherited Destroy;
end;

procedure TQuakeDecals.SetParent(const AParent: TCastleTransform);
begin
  if FParent = AParent then
    Exit;
  FreeAndNil(FScene);
  FParent := AParent;
  FCount := 0;
  FNext := 0;
  if FParent <> nil then
    BuildScene;
end;

procedure TQuakeDecals.BuildScene;
var
  Root: TX3DRootNode;
  Shape: TShapeNode;
  App: TAppearanceNode;
  Mat: TUnlitMaterialNode;
  Tex: TPixelTextureNode;
  Img: TRGBAlphaImage;
  X, Y: Integer;
  D, Ragged: Single;
begin
  { A blot with a ragged edge, tinted by each decal's color }
  Img := TRGBAlphaImage.Create(32, 32);
  for Y := 0 to 31 do
    for X := 0 to 31 do
    begin
      D := Sqrt(Sqr(X - 15.5) + Sqr(Y - 15.5)) / 16;
      Ragged := 0.12 * Sin(ArcTan2(Y - 15.5, X - 15.5) * 7) + 0.06 * Sin(ArcTan2(Y - 15.5, X - 15.5) * 13 + 1);
      Img.PixelPtr(X, Y)^ := Vector4Byte(255, 255, 255, Round(255 * EnsureRange(3 * (0.85 + Ragged - D), 0, 1)));
    end;
  Tex := TPixelTextureNode.Create;
  Tex.FdImage.Value := Img;
  Tex.RepeatS := False;
  Tex.RepeatT := False;
  FCoord := TCoordinateNode.Create;
  FTexCoord := TTextureCoordinateNode.Create;
  FColor := TColorRGBANode.Create;
  FGeom := TIndexedTriangleSetNode.Create;
  FGeom.Coord := FCoord;
  FGeom.TexCoord := FTexCoord;
  FGeom.Color := FColor;
  FGeom.Solid := False;
  Mat := TUnlitMaterialNode.Create;
  Mat.EmissiveColor := Vector3(1, 1, 1);
  App := TAppearanceNode.Create;
  App.Material := Mat;
  App.Texture := Tex;
  App.AlphaMode := amBlend;
  Shape := TShapeNode.Create;
  Shape.Geometry := FGeom;
  Shape.Appearance := App;
  Root := TX3DRootNode.Create;
  Root.AddChildren(Shape);
  FScene := TCastleScene.Create(nil);
  FScene.Name := 'decals';
  FScene.Load(Root, True);
  FScene.Collides := False;
  FScene.Pickable := False;
  FScene.CastShadows := False;
  FParent.Add(FScene);
  FDirty := False;
end;

function TQuakeDecals.FindSurface(const P: TVector3; const Reach: Single; const Down: Boolean;
  out Hit, Normal: TVector3; out Mover: Integer; out MoverOffset: TVector3): Boolean;
const
  Dirs: array[0..5] of TVector3 = (
    (X: 0; Y: 0; Z: -1), (X: 0; Y: 0; Z: 1), (X: 1; Y: 0; Z: 0), (X: -1; Y: 0; Z: 0), (X: 0; Y: 1; Z: 0),
    (X: 0; Y: -1; Z: 0));
var
  I, K, Last: Integer;
  Trace: TQuakeTrace;
  Best: Single;
begin
  Result := False;
  Best := 2;
  Mover := 0;
  MoverOffset := TVector3.Zero;
  if Down then
    Last := 0
  else
    Last := High(Dirs);
  for I := 0 to Last do
  begin
    Trace := WorldBsp.TraceHull(0, 0, TVector3.Zero, P, P + Dirs[I] * Reach);
    if Trace.StartSolid or Trace.AllSolid or (Trace.Fraction >= Best) or (Trace.Fraction >= 1) then
      Continue;
    Best := Trace.Fraction;
    Hit := Trace.EndPos;
    Normal := Trace.PlaneNormal;
    Result := True;
  end;
  { A door or a lift nearer than the level's own surface }
  for K := 0 to FMoverCount - 1 do
    for I := 0 to Last do
    begin
      Trace := WorldBsp.TraceHull(0, FMovers[K].Model, FMovers[K].Offset, P, P + Dirs[I] * Reach);
      if Trace.StartSolid or Trace.AllSolid or (Trace.Fraction >= Best) or (Trace.Fraction >= 1) then
        Continue;
      Best := Trace.Fraction;
      Hit := Trace.EndPos;
      Normal := Trace.PlaneNormal;
      Mover := FMovers[K].Model;
      MoverOffset := FMovers[K].Offset;
      Result := True;
    end;
end;

function TQuakeDecals.FloorBelow(const P: TVector3; const Reach: Single; out Hit, Normal: TVector3): Boolean;
var
  Mover: Integer;
  MoverOffset: TVector3;
begin
  Result := (WorldBsp <> nil) and FindSurface(P, Reach, True, Hit, Normal, Mover, MoverOffset);
end;

function TQuakeDecals.FindMover(const Model: Integer; out MoverOffset: TVector3): Boolean;
var
  K: Integer;
begin
  for K := 0 to FMoverCount - 1 do
    if FMovers[K].Model = Model then
    begin
      MoverOffset := FMovers[K].Offset;
      Exit(True);
    end;
  MoverOffset := TVector3.Zero;
  Result := False;
end;

procedure TQuakeDecals.BeginMovers;
begin
  FMoverCount := 0;
  FMoversFresh := True;
end;

procedure TQuakeDecals.AddMover(const Model: Integer; const QuakeOffset: TVector3);
begin
  if (WorldBsp = nil) or (Model <= 0) or (Model >= WorldBsp.ModelCount) then
    Exit;
  if FMoverCount >= Length(FMovers) then
    SetLength(FMovers, FMoverCount + 32);
  FMovers[FMoverCount].Model := Model;
  FMovers[FMoverCount].Offset := QuakeOffset;
  Inc(FMoverCount);
end;

procedure TQuakeDecals.MoveWithMovers;
var
  I: Integer;
  Ofs: TVector3;
begin
  { Only with a list of this frame: a paused view keeps its marks }
  if not FMoversFresh then
    Exit;
  FMoversFresh := False;
  I := 0;
  while I < FCount do
  begin
    if FItems[I].Mover > 0 then
    begin
      if not FindMover(FItems[I].Mover, Ofs) then
      begin
        { The door is gone (a wall that was removed, a secret door hidden) }
        Dec(FCount);
        FItems[I] := FItems[FCount];
        if FNext >= FCount then
          FNext := 0;
        FDirty := True;
        Continue;
      end;
      Ofs := QuakeToCge(Ofs);
      if not TVector3.Equals(Ofs, FItems[I].Offset) then
      begin
        FItems[I].Offset := Ofs;
        Inc(FMoved);
        FDirty := True;
      end;
    end;
    Inc(I);
  end;
end;

function TQuakeDecals.OnSurface(const P, Normal: TVector3; const Mover: Integer;
  const MoverOffset: TVector3): Boolean;
var
  Trace: TQuakeTrace;
begin
  Trace := WorldBsp.TraceHull(0, Mover, MoverOffset, P + Normal * 2, P - Normal * 2);
  Result := (Trace.Fraction < 1) and not Trace.StartSolid;
end;

function TQuakeDecals.AddCustom(const CgePos: TVector3; const Size: Single; const Color: TVector3;
  const Alpha: Single): Boolean;
var
  P, Hit, Normal, Side, Right, Up, MoverOffset: TVector3;
  Half, Angle, S, C: Single;
  Shrinks, I, Mover: Integer;
  Fits: Boolean;
begin
  Result := False;
  if (not DecalsEnabled) or (WorldBsp = nil) or (Size <= 0) then
    Exit;
  P := CgeToQuake(CgePos);
  { An impact is at the surface (or a hair inside it): look from a little
    away from every side, then further for the big marks }
  if not FindSurface(P, Max(12, Size * 1.5), False, Hit, Normal, Mover, MoverOffset) then
    Exit;
  { Two directions on the surface, turned at random }
  if Abs(Normal.Z) > 0.9 then
    Side := Vector3(1, 0, 0)
  else
    Side := Vector3(0, 0, 1);
  Right := TVector3.CrossProduct(Normal, Side).Normalize;
  Up := TVector3.CrossProduct(Normal, Right).Normalize;
  Angle := Random * 2 * Pi;
  SinCos(Angle, S, C);
  Side := Right * C + Up * S;
  Up := Up * C - Right * S;
  Right := Side;
  { A mark must lie on the level with all four corners: smaller near an
    edge, none on a thin ledge }
  Half := Size;
  Fits := False;
  for Shrinks := 0 to 2 do
  begin
    Fits := OnSurface(Hit + (Right + Up) * Half, Normal, Mover, MoverOffset) and
      OnSurface(Hit + (Right - Up) * Half, Normal, Mover, MoverOffset) and
      OnSurface(Hit - (Right + Up) * Half, Normal, Mover, MoverOffset) and
      OnSurface(Hit - (Right - Up) * Half, Normal, Mover, MoverOffset);
    if Fits then
      Break;
    Half := Half / 2;
  end;
  if not Fits then
    Exit;
  { The oldest gives its place when all are used }
  if FCount < MaxDecals then
  begin
    I := FCount;
    Inc(FCount);
  end else
  begin
    I := FNext;
    FNext := (FNext + 1) mod MaxDecals;
  end;
  { A little off the surface, further for the ones made later: no flicker
    where marks overlap }
  FItems[I].Center := QuakeToCge(Hit - MoverOffset + Normal * (0.3 + 0.002 * (FMade mod 100)));
  FItems[I].Mover := Mover;
  FItems[I].Offset := QuakeToCge(MoverOffset);
  if Mover > 0 then
    Inc(FMadeOnMovers);
  FItems[I].Right := QuakeToCge(Right * Half);
  FItems[I].Up := QuakeToCge(Up * Half);
  FItems[I].Color := Color;
  FItems[I].Alpha := Alpha;
  FItems[I].Age := 0;
  Inc(FMade);
  FDirty := True;
  Result := True;
end;

function TQuakeDecals.Add(const Kind: TDecalKind; const CgePos: TVector3): Boolean;
begin
  case Kind of
    dkBullet: Result := AddCustom(CgePos, 2.5 + Random * 1.5, Vector3(0.04, 0.04, 0.04), 0.85);
    dkScorch: Result := AddCustom(CgePos, 24 + Random * 10, Vector3(0.03, 0.03, 0.03), 0.8);
    else Result := AddCustom(CgePos, 5 + Random * 6, Vector3(0.35 + Random * 0.1, 0.0, 0.0), 0.85);
  end;
end;

procedure TQuakeDecals.Update(const SecondsPassed: Single);
var
  I: Integer;
begin
  MoveWithMovers;
  I := 0;
  while I < FCount do
  begin
    FItems[I].Age := FItems[I].Age + SecondsPassed;
    if FItems[I].Age > DecalLife - DecalFade then
      FDirty := True;
    if FItems[I].Age >= DecalLife then
    begin
      Dec(FCount);
      FItems[I] := FItems[FCount];
      if FNext >= FCount then
        FNext := 0;
      Continue;
    end;
    Inc(I);
  end;
  if FDirty then
    Rebuild;
end;

procedure TQuakeDecals.Rebuild;
var
  Pts: TVector3List;
  Tcs: TVector2List;
  Cols: TVector4List;
  Idx: TInt32List;
  I, J: Integer;
  C: TVector4;
  Mid: TVector3;
begin
  FDirty := False;
  if FScene = nil then
    Exit;
  Pts := TVector3List.Create;
  Tcs := TVector2List.Create;
  Cols := TVector4List.Create;
  Idx := TInt32List.Create;
  try
    for I := 0 to FCount - 1 do
    begin
      Mid := FItems[I].Center + FItems[I].Offset;
      Pts.Add(Mid - FItems[I].Right - FItems[I].Up);
      Pts.Add(Mid + FItems[I].Right - FItems[I].Up);
      Pts.Add(Mid + FItems[I].Right + FItems[I].Up);
      Pts.Add(Mid - FItems[I].Right + FItems[I].Up);
      Tcs.Add(Vector2(0, 0));
      Tcs.Add(Vector2(1, 0));
      Tcs.Add(Vector2(1, 1));
      Tcs.Add(Vector2(0, 1));
      C := Vector4(FItems[I].Color,
        FItems[I].Alpha * EnsureRange((DecalLife - FItems[I].Age) / DecalFade, 0, 1));
      for J := 1 to 4 do
        Cols.Add(C);
      J := I * 4;
      Idx.AddRange([J, J + 1, J + 2, J, J + 2, J + 3]);
    end;
    FCoord.SetPoint(Pts);
    FTexCoord.SetPoint(Tcs);
    FColor.SetColor(Cols);
    FGeom.SetIndex(Idx);
  finally
    Pts.Free;
    Tcs.Free;
    Cols.Free;
    Idx.Free;
  end;
end;

procedure TQuakeDecals.Clear;
begin
  FCount := 0;
  FNext := 0;
  FMoverCount := 0;
  FMoversFresh := False;
  WorldBsp := nil;
  FDirty := True;
  Rebuild;
end;

initialization
  Decals := TQuakeDecals.Create;

finalization
  FreeAndNil(Decals);
end.
