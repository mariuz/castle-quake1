{ Blob shadows: a soft dark spot on the floor under monsters and items in
  the lightmap mode, which has no shadow maps (r_shadows). One scene with
  one mesh, like the decals; QuakeModelLight lists the models of the frame. }
unit QuakeBlobShadows;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Math,
  CastleVectors, CastleTransform, CastleScene, CastleImages, CastleRenderOptions, CastleUtils, X3DNodes;

const
  { A model higher than this over the floor has no shadow; the spot fades
    out towards it }
  BlobShadowReach = 72.0;
  BlobShadowAlpha = 0.6;
  { A monster's origin is this high over its feet: no fading up to here }
  BlobShadowStand = 24.0;
  MaxBlobShadows = 96;

type
  TBlobShadow = record
    Center, Right, Up: TVector3; { CGE coordinates }
    Alpha: Single;
  end;

  TQuakeBlobShadows = class
  private
    FItems: array[0..MaxBlobShadows - 1] of TBlobShadow;
    FCount, FLastCount, FModels: Integer;
    FParent: TCastleTransform;
    FScene: TCastleScene;
    FCoord: TCoordinateNode;
    FTexCoord: TTextureCoordinateNode;
    FColor: TColorRGBANode;
    FGeom: TIndexedTriangleSetNode;
    FEmpty: Boolean;
    procedure BuildScene;
  public
    procedure SetParent(const AParent: TCastleTransform);
    { A frame's shadows: BeginFrame, Add for each model, EndFrame }
    procedure BeginFrame;
    { A model at QuakePos (its origin) of this radius: a spot where the
      floor (of the level, a door or a lift) is under it. False when there
      is none near enough, the ground is too steep or shadows are off. }
    function Add(const QuakePos: TVector3; const Radius: Single): Boolean;
    procedure EndFrame;
    { The shadows of the last frame and the models that asked for one }
    property Count: Integer read FLastCount;
    property Models: Integer read FModels;
  end;

var
  { r_shadows: spots under the models in the lightmap mode }
  BlobShadowsEnabled: Boolean = True;
  BlobShadows: TQuakeBlobShadows;

implementation

uses
  QuakeDecals;

function QuakeToCge(const V: TVector3): TVector3;
begin
  Result := Vector3(V.X, V.Z, -V.Y);
end;

procedure TQuakeBlobShadows.SetParent(const AParent: TCastleTransform);
begin
  if FParent = AParent then
    Exit;
  FreeAndNil(FScene);
  FParent := AParent;
  FCount := 0;
  FLastCount := 0;
  if FParent <> nil then
    BuildScene;
end;

procedure TQuakeBlobShadows.BuildScene;
var
  Root: TX3DRootNode;
  Shape: TShapeNode;
  App: TAppearanceNode;
  Mat: TUnlitMaterialNode;
  Tex: TPixelTextureNode;
  Img: TRGBAlphaImage;
  X, Y: Integer;
  D: Single;
begin
  { A round spot: dark to a third of its radius, then fading out }
  Img := TRGBAlphaImage.Create(32, 32);
  for Y := 0 to 31 do
    for X := 0 to 31 do
    begin
      D := Sqrt(Sqr(X - 15.5) + Sqr(Y - 15.5)) / 15.5;
      Img.PixelPtr(X, Y)^ := Vector4Byte(0, 0, 0, Round(255 * EnsureRange((1 - D) * 1.6, 0, 1)));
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
  FScene := TCastleScene.Create(FParent);
  FScene.Load(Root, True);
  FScene.Collides := False;
  FScene.Pickable := False;
  FScene.CastShadows := False;
  FParent.Add(FScene);
  FEmpty := True;
end;

procedure TQuakeBlobShadows.BeginFrame;
begin
  FCount := 0;
  FModels := 0;
end;

function TQuakeBlobShadows.Add(const QuakePos: TVector3; const Radius: Single): Boolean;
var
  Hit, Normal, Right, Up: TVector3;
  Height: Single;
begin
  Result := False;
  Inc(FModels);
  if (not BlobShadowsEnabled) or (FCount >= MaxBlobShadows) or (Radius <= 0) or (Decals = nil) then
    Exit;
  { From a little over the origin: an item's origin lies on the floor }
  if not Decals.FloorBelow(QuakePos + Vector3(0, 0, 4), BlobShadowReach + 4, Hit, Normal) then
    Exit;
  if Normal.Z < 0.7 then
    Exit;
  Height := Max(QuakePos.Z - Hit.Z, 0);
  Right := TVector3.CrossProduct(Normal, Vector3(0, 1, 0)).Normalize;
  Up := TVector3.CrossProduct(Normal, Right).Normalize;
  { Over the decals (0.3 to 0.5 off the surface) }
  FItems[FCount].Center := QuakeToCge(Hit + Normal * 0.7);
  FItems[FCount].Right := QuakeToCge(Right * Radius);
  FItems[FCount].Up := QuakeToCge(Up * Radius);
  FItems[FCount].Alpha := BlobShadowAlpha * EnsureRange(1 - (Height - BlobShadowStand) / (BlobShadowReach - BlobShadowStand), 0, 1);
  Inc(FCount);
  Result := True;
end;

procedure TQuakeBlobShadows.EndFrame;
var
  Pts: TVector3List;
  Tcs: TVector2List;
  Cols: TVector4List;
  Idx: TInt32List;
  I, J: Integer;
begin
  FLastCount := FCount;
  if (FScene = nil) or (FEmpty and (FCount = 0)) then
    Exit;
  FEmpty := FCount = 0;
  Pts := TVector3List.Create;
  Tcs := TVector2List.Create;
  Cols := TVector4List.Create;
  Idx := TInt32List.Create;
  try
    for I := 0 to FCount - 1 do
    begin
      Pts.Add(FItems[I].Center - FItems[I].Right - FItems[I].Up);
      Pts.Add(FItems[I].Center + FItems[I].Right - FItems[I].Up);
      Pts.Add(FItems[I].Center + FItems[I].Right + FItems[I].Up);
      Pts.Add(FItems[I].Center - FItems[I].Right + FItems[I].Up);
      Tcs.Add(Vector2(0, 0));
      Tcs.Add(Vector2(1, 0));
      Tcs.Add(Vector2(1, 1));
      Tcs.Add(Vector2(0, 1));
      for J := 1 to 4 do
        Cols.Add(Vector4(1, 1, 1, FItems[I].Alpha));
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

initialization
  BlobShadows := TQuakeBlobShadows.Create;

finalization
  FreeAndNil(BlobShadows);
end.
