{ Quake 1 Alias MDL (version 6) model loader and scene builder. }
unit QuakeMdl;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Generics.Collections, Math,
  CastleVectors, CastleScene, CastleTransform, X3DNodes, CastleLog,
  CastleImages, CastleUtils, CastleRenderOptions, CastleQuaternions,
  QuakePak, QuakePalette, QuakeLight;

type
  { Single triangle in MDL }
  TMdlTriangle = record
    FacesFront: Integer;
    Vertices: array[0..2] of Integer;
  end;

  { Texture coordinate per vertex }
  TMdlTexCoord = record
    OnSeam: Integer;
    S, T: Integer;
  end;

  { Single frame vertex positions }
  { Where a surface's texture is in the joined skin image of an MD3 or IQM
    model, in texture coordinates }
  TSkinPart = record
    U0, UScale, V0, VScale: Single;
  end;
  TSkinParts = array of TSkinPart;

  TMdlFrame = class
  public
    Name: String;
    Coords: TVector3List;
    Normals: TVector3List;
    constructor Create;
    destructor Destroy; override;
  end;

  TMdlFrameList = specialize TObjectList<TMdlFrame>;

  { Range of keyframes forming one animation (QuakeC $frame groups) }
  TMdlSequence = record
    First: Integer;
    Count: Integer;
    Loop: Boolean;
  end;

  { Quake 1 Alias MDL model }
  TQuakeMdl = class
  private
    FModelName: String;
    FNumSkins: Integer;
    FFlags: Cardinal;
    FSkinWidth: Integer;
    FSkinHeight: Integer;
    FNumVerts: Integer;
    FNumTris: Integer;
    FSkinImageIds: TStringList;
    { The palette indices of each skin (the first frame of a skin group),
      for the skins in a player's colors }
    FSkinPixels: array of TBytes;
    { The image of a skin's fullbright pixels alone ('-': it has none, '':
      not looked at yet), by skin }
    FSkinGlowIds: array of String;
    { The pixel sizes of the parts of a joined skin (MD3, IQM): the
      textures of its other skins are drawn at these sizes }
    FPartWidths, FPartHeights: array of Integer;
    FSourcePath: String;
    { MD3 tags: the names, and each frame's place of each tag (frame *
      tag count + tag), in CGE coordinates }
    FTagNames: TStringList;
    FTagOrigins: array of TVector3;
    FTagRotations: array of TQuaternion;
    FTriangles: array of TMdlTriangle;
    FTexCoords: array of TMdlTexCoord;
    FFrames: TMdlFrameList;
    FIndices: TInt32List;
    FBaseUVs: TVector2List;
  public
    constructor Create(const AModelName: String);
    destructor Destroy; override;

    { Load MDL (or, by its first bytes, MD3) from stream }
    function LoadFromStream(const Stream: TStream): Boolean;
    { Quake III's MD3: its surfaces as one mesh, their textures side by side }
    function LoadMd3(const Data: TBytes): Boolean;
    { Inter-Quake Model: its meshes as one mesh, the skeleton's poses
      applied to the vertices for every frame }
    function LoadIqm(const Data: TBytes): Boolean;
    procedure JoinSkin(const Textures: array of String; out Parts: TSkinParts; out W, H: Integer;
      out Missing: String);
    { One more skin of a joined model, in the layout of the first }
    procedure AddJoinedSkin(const Textures: array of String; var Missing: String);
    { The textures of skin SkinIndex from "<model path>_<skin>.skin" (lines
      "surface,texture" as DarkPlaces and FTE read them): Textures holds
      the Defaults with the listed surfaces' replaced. False without the file. }
    function SkinFileTextures(const SkinIndex: Integer; const PartNames, Defaults: array of String;
      out Textures: TStringArray): Boolean;
    { Skin 0 (the model's own textures, or its _0.skin file's) and the
      skins of the _1.skin, _2.skin... files after it }
    procedure JoinSkins(const PartNames, Defaults: array of String; out Parts: TSkinParts; out W, H: Integer;
      out Missing: String);

    { Create a new TCastleScene displaying this model; Colors (a client's
      svc_updatecolors byte: shirt * 16 + pants) above 0 paint the skin's
      shirt and pants rows in those colors (R_TranslatePlayerSkin) }
    function CreateScene(const SkinIndex: Integer = 0; const Colors: Integer = 0): TCastleScene;

    { The image id of a skin in Colors, made (and cached) when first asked for }
    function ColoredSkinId(const SkinIndex, Colors: Integer): String;
    function GlowSkinId(const SkinIndex: Integer): String;

    { Set active animation frame on an existing scene }
    procedure ApplyFrame(const Scene: TCastleScene; const FrameIndex: Integer);

    { Show a pose interpolated between two keyframes (Blend 0 = FrameA, 1 = FrameB) }
    procedure ApplyLerp(const Scene: TCastleScene; const FrameA, FrameB: Integer;
      const Blend: Single);

    { Sequence of Count frames starting at First, or the first frame alone
      when the model does not have these frames (e.g. a replacement model). }
    function Sequence(const First, Count: Integer; const Loop: Boolean): TMdlSequence;

    { Find frame index by name prefix, e.g. "stand", "walk", "attack" }
    function FindFrame(const NamePrefix: String): Integer;
    function GetFrameCount: Integer; inline;

    { MD3 tags (a hand to hold a weapon, a neck for a head) }
    function TagCount: Integer;
    { -1 when the model has no tag of this name }
    function TagIndex(const TagName: String): Integer;
    { Where tag Tag is in frame Frame, in the model's space (CGE) }
    function TagPlace(const Frame, Tag: Integer; out Origin: TVector3; out Rotation: TQuaternion): Boolean;
    { The same in Quake's coordinates, as the tag's origin and its
      forward, left and up axes (for the progs' gettaginfo) }
    function TagAxes(const Frame, Tag: Integer; out Origin, Forward, Left, Up: TVector3): Boolean;

    property ModelName: String read FModelName;
    { Where the model's file is in the paks, for its .skin files }
    property SourcePath: String read FSourcePath write FSourcePath;
    property FrameCount: Integer read GetFrameCount;
    property Frames: TMdlFrameList read FFrames;
    property SkinCount: Integer read FNumSkins;
    { EF_ROCKET, EF_GRENADE, EF_GIB, EF_ROTATE... from the header }
    property Flags: Cardinal read FFlags;
  end;

  { Plays a TMdlSequence on one scene, interpolating between keyframes
    (like r_lerpmodels in later Quake engines) instead of snapping 10 times a second. }
  TMdlAnimator = class
  private
    FMdl: TQuakeMdl;
    FScene: TCastleScene;
    FSequence: TMdlSequence;
    FTime: Single;
    FLastA, FLastB: Integer;
    FLastBlend: Single;
  public
    { Keyframes per second; Quake animates monsters and weapons at 10 Hz }
    FramesPerSecond: Single;
    { When False, the pose snaps to whole keyframes (cheaper: the mesh changes
      only 10 times a second), like the original renderer. }
    Interpolate: Boolean;
    constructor Create(const AMdl: TQuakeMdl; const AScene: TCastleScene);
    { Start a sequence. When it is already playing, it continues unless Restart. }
    procedure Play(const Seq: TMdlSequence; const Restart: Boolean = False);
    { Advance time and update the scene pose }
    procedure Update(const SecondsPassed: Single);
    { True when a non-looping sequence reached its last frame }
    function Finished: Boolean;
    { Index of the current keyframe within the sequence (0 = first) }
    function FrameIndex: Integer;
    property Sequence: TMdlSequence read FSequence;
  end;

  TQuakeMdlCache = specialize TObjectDictionary<String, TQuakeMdl>;

  { Model manager / cache }
  TQuakeMdlManager = class
  private
    FCache: TQuakeMdlCache;
  public
    constructor Create;
    destructor Destroy; override;

    { Get or load model from PAK, e.g. "progs/armor.mdl", "progs/soldier.mdl" }
    function GetModel(const APath: String): TQuakeMdl;
  end;

var
  MdlManager: TQuakeMdlManager;

{ A palette index of a player skin in the colors shirt * 16 + pants }
function TranslatePlayerColor(const Index, Colors: Integer): Byte;

{ R_RotateForEntity: Quake angles (pitch, yaw, roll in degrees) as a CGE
  rotation (axis and angle): yaw, then pitch, then roll }
function QuakeAnglesRotation(const Angles: TVector3): TVector4;

{ An entity's alpha (FitzQuake / QuakeSpasm, 0..1) on a model or sprite
  scene: blended below 1, else back to OpaqueMode (the scene's own) }
procedure SetSceneOpacity(const Scene: TCastleScene; const Opacity: Single;
  const OpaqueMode: TAlphaMode);

{ An entity attached to a tag of another one's model (setattachment): its
  own place and rotation are relative to the tag, the tag's to the parent
  model. All in CGE coordinates, rotations as axis and angle. By reference: FPC 3.2.2 for
  AArch64 stops with an internal error on so many small records by value. }
procedure ComposeAttachment(constref ParentPos: TVector3; constref ParentRot: TVector4;
  constref TagOrigin: TVector3; constref TagRot: TQuaternion; constref ChildPos: TVector3;
  constref ChildRot: TVector4; out Pos: TVector3; out Rot: TVector4);
{ A tag's rotation in CGE coordinates from where it turns Quake's X
  (forward), Y (left) and Z (up), given in Quake's coordinates }
function TagAxesRotation(constref Forward, Left, Up: TVector3): TQuaternion;

implementation

uses
  QuakeModelLight;

const
  { The appearance of a model's fullbright pixels (CreateScene) }
  GlowAppearanceName = 'QuakeModelGlow';

type
  TMdlHeader = packed record
    Ident: array[0..3] of AnsiChar; { 'IDPO' }
    Version: Cardinal;              { 6 }
    Scale: TVector3;
    Origin: TVector3;
    BoundingRadius: Single;
    EyePosition: TVector3;
    NumSkins: Cardinal;
    SkinWidth: Cardinal;
    SkinHeight: Cardinal;
    NumVerts: Cardinal;
    NumTris: Cardinal;
    NumFrames: Cardinal;
    SyncType: Cardinal;
    Flags: Cardinal;
    Size: Single;
  end;

  TTriVert = packed record
    V: array[0..2] of Byte;
    LightNormalIndex: Byte;
  end;

{ TMdlFrame }

constructor TMdlFrame.Create;
begin
  inherited Create;
  Coords := TVector3List.Create;
  Normals := TVector3List.Create;
end;

destructor TMdlFrame.Destroy;
begin
  Coords.Free;
  Normals.Free;
  inherited Destroy;
end;

{ TQuakeMdl }

constructor TQuakeMdl.Create(const AModelName: String);
begin
  inherited Create;
  FModelName := AModelName;
  FSkinImageIds := TStringList.Create;
  FTagNames := TStringList.Create;
  FFrames := TMdlFrameList.Create(True);
  FIndices := TInt32List.Create;
  FBaseUVs := TVector2List.Create;
end;

destructor TQuakeMdl.Destroy;
begin
  FSkinImageIds.Free;
  FTagNames.Free;
  FFrames.Free;
  FIndices.Free;
  FBaseUVs.Free;
  inherited Destroy;
end;

function TQuakeMdl.TagCount: Integer;
begin
  Result := FTagNames.Count;
end;

function TQuakeMdl.TagIndex(const TagName: String): Integer;
begin
  Result := FTagNames.IndexOf(LowerCase(TagName));
end;

function TQuakeMdl.TagPlace(const Frame, Tag: Integer; out Origin: TVector3; out Rotation: TQuaternion): Boolean;
var
  I: Integer;
begin
  Origin := TVector3.Zero;
  Rotation := TQuaternion.ZeroRotation;
  Result := False;
  if (Tag < 0) or (Tag >= FTagNames.Count) then
    Exit;
  I := EnsureRange(Frame, 0, Max(0, FFrames.Count - 1)) * FTagNames.Count + Tag;
  if I > High(FTagOrigins) then
    Exit;
  Origin := FTagOrigins[I];
  Rotation := FTagRotations[I];
  Result := True;
end;

procedure ComposeAttachment(constref ParentPos: TVector3; constref ParentRot: TVector4;
  constref TagOrigin: TVector3; constref TagRot: TQuaternion; constref ChildPos: TVector3;
  constref ChildRot: TVector4; out Pos: TVector3; out Rot: TVector4);
var
  PQ, Q: TQuaternion;
begin
  PQ := QuatFromAxisAngle(ParentRot, True);
  Q := PQ * TagRot;
  Pos := ParentPos + PQ.Rotate(TagOrigin) + Q.Rotate(ChildPos);
  Rot := (Q * QuatFromAxisAngle(ChildRot, True)).ToAxisAngle;
end;

function TQuakeMdl.TagAxes(const Frame, Tag: Integer; out Origin, Forward, Left, Up: TVector3): Boolean;
var
  O, V: TVector3;
  Q: TQuaternion;
begin
  Result := TagPlace(Frame, Tag, O, Q);
  { CGE (x, y, z) is Quake (x, -z, y) }
  Origin := Vector3(O.X, -O.Z, O.Y);
  V := Q.Rotate(Vector3(1, 0, 0));
  Forward := Vector3(V.X, -V.Z, V.Y);
  V := Q.Rotate(Vector3(0, 0, -1));
  Left := Vector3(V.X, -V.Z, V.Y);
  V := Q.Rotate(Vector3(0, 1, 0));
  Up := Vector3(V.X, -V.Z, V.Y);
end;

function TagAxesRotation(constref Forward, Left, Up: TVector3): TQuaternion;
var
  M: TMatrix3;
begin
  { As a matrix of CGE's axes: X stays, CGE's Y is Quake's Z, CGE's Z is
    Quake's -Y }
  M.Columns[0] := QuakeToCge(Forward).Normalize;
  M.Columns[1] := QuakeToCge(Up).Normalize;
  M.Columns[2] := -QuakeToCge(Left).Normalize;
  Result := QuatFromRotationMatrix(M);
end;

function TQuakeMdl.GetFrameCount: Integer;
begin
  Result := FFrames.Count;
end;

function TQuakeMdl.LoadFromStream(const Stream: TStream): Boolean;
var
  Hdr: TMdlHeader;
  I, J, K: Integer;
  SkinGroup: Cardinal;
  NbSkins: Cardinal;
  SkinBuf: array of Byte;
  SkinSize: Integer;
  ImgId: String;
  Img: TRGBAlphaImage;
  Tri: TMdlTriangle;
  Tc: TMdlTexCoord;
  FrameType: Cardinal;
  BBoxMin, BBoxMax: TTriVert;
  FrameName: array[0..15] of AnsiChar;
  NameStr: String;
  VertBuf: array of TTriVert;
  Frame: TMdlFrame;
  VPos: TVector3;
  NbGroupFrames: Cardinal;
  U, V: Single;
  Magic: array[0..3] of AnsiChar;
  Whole: TBytes;
begin
  Result := False;
  { An MD3 (Quake III) model under any name: by its first bytes }
  if Stream.Size >= 4 then
  begin
    Stream.ReadBuffer(Magic, 4);
    Stream.Position := Stream.Position - 4;
    if (Magic[0] = 'I') and (Magic[1] = 'D') and (Magic[2] = 'P') and (Magic[3] = '3') then
    begin
      SetLength(Whole, Stream.Size - Stream.Position);
      Stream.ReadBuffer(Whole[0], Length(Whole));
      Exit(LoadMd3(Whole));
    end;
    { "INTERQUAKEMODEL": an IQM }
    if (Magic[0] = 'I') and (Magic[1] = 'N') and (Magic[2] = 'T') and (Magic[3] = 'E') then
    begin
      SetLength(Whole, Stream.Size - Stream.Position);
      Stream.ReadBuffer(Whole[0], Length(Whole));
      Exit(LoadIqm(Whole));
    end;
  end;
  if Stream.Size < SizeOf(TMdlHeader) then
    Exit;

  Stream.ReadBuffer(Hdr, SizeOf(TMdlHeader));
  if (Hdr.Ident[0] <> 'I') or (Hdr.Ident[1] <> 'D') or
     (Hdr.Ident[2] <> 'P') or (Hdr.Ident[3] <> 'O') or
     (Hdr.Version <> 6) then
  begin
    WritelnWarning('QuakeMdl', 'Invalid MDL file "%s"', [FModelName]);
    Exit;
  end;

  FNumSkins := Hdr.NumSkins;
  FFlags := Hdr.Flags;
  FSkinWidth := Hdr.SkinWidth;
  FSkinHeight := Hdr.SkinHeight;
  FNumVerts := Hdr.NumVerts;
  FNumTris := Hdr.NumTris;

  SkinSize := FSkinWidth * FSkinHeight;
  SetLength(SkinBuf, SkinSize);

  { Read skins }
  for I := 0 to FNumSkins - 1 do
  begin
    Stream.ReadBuffer(SkinGroup, 4);
    if SkinGroup = 0 then
    begin
      Stream.ReadBuffer(SkinBuf[0], SkinSize);
      ImgId := 'mdl/' + FModelName + '/skin' + IntToStr(I);
      FSkinImageIds.Add(ImgId);
      SetLength(FSkinPixels, Length(FSkinPixels) + 1);
      FSkinPixels[High(FSkinPixels)] := Copy(SkinBuf, 0, SkinSize);
      if Palette.HasPalette and (SkinSize > 0) then
      begin
        Img := Palette.DecodeIndexed(@SkinBuf[0], FSkinWidth, FSkinHeight, 255);
        Palette.CacheImage(ImgId, Img);
      end;
    end else
    begin
      Stream.ReadBuffer(NbSkins, 4);
      Stream.Seek(NbSkins * 4, soFromCurrent); { skip time intervals }
      for J := 0 to NbSkins - 1 do
      begin
        Stream.ReadBuffer(SkinBuf[0], SkinSize);
        if J = 0 then
        begin
          ImgId := 'mdl/' + FModelName + '/skin' + IntToStr(I);
          FSkinImageIds.Add(ImgId);
          SetLength(FSkinPixels, Length(FSkinPixels) + 1);
          FSkinPixels[High(FSkinPixels)] := Copy(SkinBuf, 0, SkinSize);
          if Palette.HasPalette and (SkinSize > 0) then
          begin
            Img := Palette.DecodeIndexed(@SkinBuf[0], FSkinWidth, FSkinHeight, 255);
            Palette.CacheImage(ImgId, Img);
          end;
        end;
      end;
    end;
  end;

  { Read texture coordinates }
  SetLength(FTexCoords, FNumVerts);
  for I := 0 to FNumVerts - 1 do
  begin
    Stream.ReadBuffer(Tc.OnSeam, 4);
    Stream.ReadBuffer(Tc.S, 4);
    Stream.ReadBuffer(Tc.T, 4);
    FTexCoords[I] := Tc;

    U := (Tc.S + 0.5) / Max(1, FSkinWidth);
    V := 1.0 - (Tc.T + 0.5) / Max(1, FSkinHeight);
    FBaseUVs.Add(Vector2(U, V));
  end;

  { Read triangles }
  SetLength(FTriangles, FNumTris);
  for I := 0 to FNumTris - 1 do
  begin
    Stream.ReadBuffer(Tri.FacesFront, 4);
    Stream.ReadBuffer(Tri.Vertices[0], 12);
    FTriangles[I] := Tri;

    FIndices.Add(Tri.Vertices[0]);
    FIndices.Add(Tri.Vertices[1]);
    FIndices.Add(Tri.Vertices[2]);
  end;

  { Read frames }
  SetLength(VertBuf, FNumVerts);
  for I := 0 to Hdr.NumFrames - 1 do
  begin
    Stream.ReadBuffer(FrameType, 4);
    if FrameType = 0 then
    begin
      Stream.ReadBuffer(BBoxMin, SizeOf(TTriVert));
      Stream.ReadBuffer(BBoxMax, SizeOf(TTriVert));
      Stream.ReadBuffer(FrameName[0], 16);
      NameStr := LowerCase(Trim(PAnsiChar(@FrameName[0])));

      Stream.ReadBuffer(VertBuf[0], FNumVerts * SizeOf(TTriVert));

      Frame := TMdlFrame.Create;
      Frame.Name := NameStr;
      for J := 0 to FNumVerts - 1 do
      begin
        VPos := Vector3(
          VertBuf[J].V[0] * Hdr.Scale[0] + Hdr.Origin[0],
          VertBuf[J].V[1] * Hdr.Scale[1] + Hdr.Origin[1],
          VertBuf[J].V[2] * Hdr.Scale[2] + Hdr.Origin[2]);
        Frame.Coords.Add(QuakeToCge(VPos));
      end;
      FFrames.Add(Frame);
    end else
    begin
      Stream.ReadBuffer(NbGroupFrames, 4);
      Stream.ReadBuffer(BBoxMin, SizeOf(TTriVert));
      Stream.ReadBuffer(BBoxMax, SizeOf(TTriVert));
      Stream.Seek(NbGroupFrames * 4, soFromCurrent); { skip times }

      for K := 0 to NbGroupFrames - 1 do
      begin
        Stream.ReadBuffer(BBoxMin, SizeOf(TTriVert));
        Stream.ReadBuffer(BBoxMax, SizeOf(TTriVert));
        Stream.ReadBuffer(FrameName[0], 16);
        NameStr := LowerCase(Trim(PAnsiChar(@FrameName[0])));

        Stream.ReadBuffer(VertBuf[0], FNumVerts * SizeOf(TTriVert));

        Frame := TMdlFrame.Create;
        Frame.Name := NameStr;
        for J := 0 to FNumVerts - 1 do
        begin
          VPos := Vector3(
            VertBuf[J].V[0] * Hdr.Scale[0] + Hdr.Origin[0],
            VertBuf[J].V[1] * Hdr.Scale[1] + Hdr.Origin[1],
            VertBuf[J].V[2] * Hdr.Scale[2] + Hdr.Origin[2]);
          Frame.Coords.Add(QuakeToCge(VPos));
        end;
        FFrames.Add(Frame);
      end;
    end;
  end;

  Result := (FFrames.Count > 0) and (FNumTris > 0);
end;

{$I quakemdl_md3.inc}
{$I quakemdl_iqm.inc}

{ R_TranslatePlayerSkin: the shirt rows (16..31) and the pants rows
  (96..111) take the row of the chosen color, reversed for the colors of
  the second half of the palette (as Quake does) }
function TranslatePlayerColor(const Index, Colors: Integer): Byte;
var
  Top, Bottom, I: Integer;
begin
  Result := Index;
  Top := ((Colors shr 4) and 15) * 16;
  Bottom := (Colors and 15) * 16;
  if (Index >= 16) and (Index < 32) then
  begin
    I := Index - 16;
    if Top < 128 then
      Result := Top + I
    else
      Result := Top + 15 - I;
  end else
  if (Index >= 96) and (Index < 112) then
  begin
    I := Index - 96;
    if Bottom < 128 then
      Result := Bottom + I
    else
      Result := Bottom + 15 - I;
  end;
end;

function TQuakeMdl.ColoredSkinId(const SkinIndex, Colors: Integer): String;
var
  Pixels: TBytes;
  I: Integer;
  Img: TCastleImage;
begin
  Result := '';
  if (SkinIndex < 0) or (SkinIndex >= FSkinImageIds.Count) then
    Exit;
  Result := FSkinImageIds[SkinIndex];
  if (Colors <= 0) or (SkinIndex >= Length(FSkinPixels)) or (Length(FSkinPixels[SkinIndex]) = 0) or
     not Palette.HasPalette then
    Exit;
  Result := Result + '_colors' + IntToStr(Colors and 255);
  if Palette.GetCachedImage(Result) <> nil then
    Exit;
  Pixels := Copy(FSkinPixels[SkinIndex]);
  for I := 0 to High(Pixels) do
    Pixels[I] := TranslatePlayerColor(Pixels[I], Colors);
  Img := Palette.DecodeIndexed(@Pixels[0], FSkinWidth, FSkinHeight, 255);
  Palette.CacheImage(Result, Img);
  WritelnLog('QuakeMdl', 'Skin %d of "%s" in colors %d %d', [SkinIndex, FModelName, (Colors shr 4) and 15,
    Colors and 15]);
end;

{ The pixels of a skin in the palette's fullbright range (224..254: eyes,
  flames, the lights of a suit) as an image of their own, the rest
  transparent: '' when the skin has none. A lit model draws it on top of
  itself at full brightness, as the world's textures keep theirs. }
function TQuakeMdl.GlowSkinId(const SkinIndex: Integer): String;
var
  Pixels: TBytes;
  I, N: Integer;
begin
  Result := '';
  if (SkinIndex < 0) or (SkinIndex >= Length(FSkinPixels)) or (Length(FSkinPixels[SkinIndex]) = 0) or
     (Length(FSkinPixels[SkinIndex]) < FSkinWidth * FSkinHeight) or not Palette.HasPalette then
    Exit;
  if Length(FSkinGlowIds) <= SkinIndex then
    SetLength(FSkinGlowIds, SkinIndex + 1);
  if FSkinGlowIds[SkinIndex] = '-' then
    Exit;
  if FSkinGlowIds[SkinIndex] <> '' then
    Exit(FSkinGlowIds[SkinIndex]);
  { Index 255 is the transparent one of DecodeIndexed: the others become it }
  Pixels := Copy(FSkinPixels[SkinIndex]);
  N := 0;
  for I := 0 to High(Pixels) do
    if (Pixels[I] >= 224) and (Pixels[I] < 255) then
      Inc(N)
    else
      Pixels[I] := 255;
  if N = 0 then
  begin
    FSkinGlowIds[SkinIndex] := '-';
    Exit;
  end;
  Result := FSkinImageIds[SkinIndex] + '_glow';
  Palette.CacheImage(Result, Palette.DecodeIndexed(@Pixels[0], FSkinWidth, FSkinHeight, 255));
  FSkinGlowIds[SkinIndex] := Result;
  WritelnLog('QuakeMdl', 'Skin %d of "%s": %d fullbright pixels keep their brightness', [SkinIndex, FModelName, N]);
end;

function TQuakeMdl.CreateScene(const SkinIndex: Integer; const Colors: Integer): TCastleScene;
var
  Root: TX3DRootNode;
  Shape: TShapeNode;
  Geom: TIndexedTriangleSetNode;
  CoordNode: TCoordinateNode;
  TexCoordNode: TTextureCoordinateNode;
  App: TAppearanceNode;
  UnlitMat: TUnlitMaterialNode;
  TexNode: TImageTextureNode;
  TexProps: TTexturePropertiesNode;
  SkinId, GlowId: String;
  GlowApp: TAppearanceNode;
  GlowMat: TUnlitMaterialNode;
  GlowShape: TShapeNode;
  NormalNode: TNormalNode;
  FlatNormals: TVector3List;
  I: Integer;
begin
  Result := TCastleScene.Create(nil);
  if FFrames.Count = 0 then
    Exit;

  Root := TX3DRootNode.Create;
  Shape := TShapeNode.Create;

  CoordNode := TCoordinateNode.Create;
  CoordNode.SetPoint(FFrames[0].Coords);

  TexCoordNode := TTextureCoordinateNode.Create;
  TexCoordNode.SetPoint(FBaseUVs);

  Geom := TIndexedTriangleSetNode.Create;
  Geom.Coord := CoordNode;
  Geom.TexCoord := TexCoordNode;
  Geom.SetIndex(FIndices);
  Geom.Solid := False; { two-sided for weapons and cape ribbons }

  { Models are unlit, so normals are not used. Give a constant normal per
    vertex: otherwise the engine regenerates smooth normals each time
    the animation changes the vertices. }
  NormalNode := TNormalNode.Create;
  FlatNormals := TVector3List.Create;
  try
    FlatNormals.Count := FNumVerts;
    for I := 0 to FNumVerts - 1 do
      FlatNormals.L[I] := Vector3(0, 1, 0);
    NormalNode.SetVector(FlatNormals);
  finally
    FlatNormals.Free;
  end;
  Geom.Normal := NormalNode;

  App := TAppearanceNode.Create;
  UnlitMat := TUnlitMaterialNode.Create;
  UnlitMat.EmissiveColor := Vector3(1, 1, 1);
  App.Material := UnlitMat;

  if (SkinIndex >= 0) and (SkinIndex < FSkinImageIds.Count) then
    SkinId := ColoredSkinId(SkinIndex, Colors)
  else if FSkinImageIds.Count > 0 then
    SkinId := ColoredSkinId(0, Colors)
  else
    SkinId := '';

  if SkinId <> '' then
  begin
    TexProps := TTexturePropertiesNode.Create;
    SetupTextureFilter(TexProps, False);

    TexNode := TImageTextureNode.Create;
    TexNode.SetUrl(['quaketex:/' + SkinId]);
    TexNode.TextureProperties := TexProps;
    App.Texture := TexNode;
  end;

  Shape.Geometry := Geom;
  Shape.Appearance := App;
  Root.AddChildren(Shape);

  { The skin's fullbright pixels once more, not tinted: the same geometry
    (so every pose follows) with the image of those pixels alone, blended
    so it is drawn after the model itself, at the same depth }
  if SkinId <> '' then
    GlowId := GlowSkinId(EnsureRange(SkinIndex, 0, FSkinImageIds.Count - 1))
  else
    GlowId := '';
  if (GlowId <> '') and not ModelIsFullBright(FModelName) then
  begin
    GlowApp := TAppearanceNode.Create;
    GlowApp.X3DName := GlowAppearanceName;
    GlowMat := TUnlitMaterialNode.Create;
    GlowMat.EmissiveColor := Vector3(1, 1, 1);
    GlowApp.Material := GlowMat;
    GlowApp.AlphaMode := amBlend;
    TexProps := TTexturePropertiesNode.Create;
    SetupTextureFilter(TexProps, False);
    TexNode := TImageTextureNode.Create;
    TexNode.SetUrl(['quaketex:/' + GlowId]);
    TexNode.TextureProperties := TexProps;
    GlowApp.Texture := TexNode;
    GlowShape := TShapeNode.Create;
    GlowShape.Geometry := Geom;
    GlowShape.Appearance := GlowApp;
    Root.AddChildren(GlowShape);
  end;

  Result.Load(Root, True);
  { The model takes the world's light (QuakeModelLight) }
  RegisterModelScene(Result, UnlitMat, ModelIsFullBright(FModelName));
  { Bounding box collisions, like Quake entity hulls. A precise triangle
    octree would have to be rebuilt every time the animated mesh changes. }
  Result.PreciseCollisions := False;
  Result.Collides := True;
end;

procedure TQuakeMdl.ApplyFrame(const Scene: TCastleScene; const FrameIndex: Integer);
var
  Shape: TShapeNode;
  Geom: TIndexedTriangleSetNode;
  CoordNode: TCoordinateNode;
  Idx: Integer;
begin
  if (Scene = nil) or (Scene.RootNode = nil) or (FFrames.Count = 0) then
    Exit;

  Idx := FrameIndex mod FFrames.Count;
  if Idx < 0 then Idx := 0;

  Shape := Scene.RootNode.FindNode(TShapeNode, '') as TShapeNode;
  if (Shape <> nil) and (Shape.Geometry is TIndexedTriangleSetNode) then
  begin
    Geom := TIndexedTriangleSetNode(Shape.Geometry);
    if Geom.Coord is TCoordinateNode then
    begin
      CoordNode := TCoordinateNode(Geom.Coord);
      CoordNode.SetPoint(FFrames[Idx].Coords);
    end;
  end;
end;

procedure TQuakeMdl.ApplyLerp(const Scene: TCastleScene; const FrameA, FrameB: Integer;
  const Blend: Single);
var
  Shape: TShapeNode;
  Geom: TIndexedTriangleSetNode;
  CoordNode: TCoordinateNode;
  A, B: TVector3List;
  Points: TVector3List;
  I: Integer;
begin
  if (Scene = nil) or (Scene.RootNode = nil) or (FFrames.Count = 0) then
    Exit;
  if (Blend <= 0) or (FrameA = FrameB) then
  begin
    ApplyFrame(Scene, FrameA);
    Exit;
  end;
  if Blend >= 1 then
  begin
    ApplyFrame(Scene, FrameB);
    Exit;
  end;

  Shape := Scene.RootNode.FindNode(TShapeNode, '') as TShapeNode;
  if (Shape = nil) or not (Shape.Geometry is TIndexedTriangleSetNode) then
    Exit;
  Geom := TIndexedTriangleSetNode(Shape.Geometry);
  if not (Geom.Coord is TCoordinateNode) then
    Exit;
  CoordNode := TCoordinateNode(Geom.Coord);

  A := FFrames[EnsureRange(FrameA, 0, FFrames.Count - 1)].Coords;
  B := FFrames[EnsureRange(FrameB, 0, FFrames.Count - 1)].Coords;
  Points := TVector3List.Create;
  try
    Points.Count := A.Count;
    for I := 0 to A.Count - 1 do
      Points.L[I] := A.L[I] + (B.L[I] - A.L[I]) * Blend;
    CoordNode.SetPoint(Points);
  finally
    Points.Free;
  end;
end;

function TQuakeMdl.Sequence(const First, Count: Integer; const Loop: Boolean): TMdlSequence;
begin
  if (First >= 0) and (Count > 0) and (First + Count <= FFrames.Count) then
  begin
    Result.First := First;
    Result.Count := Count;
  end else
  begin
    Result.First := 0;
    Result.Count := 1;
  end;
  Result.Loop := Loop;
end;

{ TMdlAnimator }

constructor TMdlAnimator.Create(const AMdl: TQuakeMdl; const AScene: TCastleScene);
begin
  inherited Create;
  FMdl := AMdl;
  FScene := AScene;
  FramesPerSecond := 10.0;
  Interpolate := True;
  FSequence.First := 0;
  FSequence.Count := 1;
  FSequence.Loop := True;
  FLastA := -1;
end;

procedure TMdlAnimator.Play(const Seq: TMdlSequence; const Restart: Boolean);
begin
  if Restart or (Seq.First <> FSequence.First) or (Seq.Count <> FSequence.Count) or
     (Seq.Loop <> FSequence.Loop) then
  begin
    FSequence := Seq;
    FTime := 0;
  end;
end;

function TMdlAnimator.Finished: Boolean;
begin
  Result := (not FSequence.Loop) and (FTime * FramesPerSecond >= FSequence.Count - 1);
end;

function TMdlAnimator.FrameIndex: Integer;
begin
  if FSequence.Count <= 0 then
    Exit(0);
  Result := Trunc(FTime * FramesPerSecond);
  if FSequence.Loop then
    Result := Result mod FSequence.Count
  else
    Result := Min(Result, FSequence.Count - 1);
end;

procedure TMdlAnimator.Update(const SecondsPassed: Single);
var
  Pos, Blend: Single;
  A, B: Integer;
begin
  if (FMdl = nil) or (FScene = nil) or (FSequence.Count <= 0) then
    Exit;

  FTime := FTime + SecondsPassed;
  if FSequence.Loop then
    FTime := FloatModulo(FTime, FSequence.Count / FramesPerSecond);
  Pos := FTime * FramesPerSecond;
  if FSequence.Loop then
  begin
    Pos := FloatModulo(Pos, FSequence.Count);
    A := Min(Trunc(Pos), FSequence.Count - 1);
    B := (A + 1) mod FSequence.Count;
  end else
  begin
    Pos := Min(Pos, FSequence.Count - 1);
    A := Trunc(Pos);
    B := Min(A + 1, FSequence.Count - 1);
  end;
  if (A = B) or not Interpolate then
    Blend := 0
  else
    Blend := Pos - A;

  { Off-screen (frustum culled) models keep their animation time but
    do not need a new pose; they catch up on the frame they are seen again. }
  if not FScene.WasVisible then
    Exit;

  A := FSequence.First + A;
  B := FSequence.First + B;
  { Avoid re-uploading an unchanged pose (single-frame idle, finished death) }
  if (A = FLastA) and (B = FLastB) and SameValue(Blend, FLastBlend, 0.001) then
    Exit;
  FLastA := A;
  FLastB := B;
  FLastBlend := Blend;
  FMdl.ApplyLerp(FScene, A, B, Blend);
end;

function TQuakeMdl.FindFrame(const NamePrefix: String): Integer;
var
  I: Integer;
  Target: String;
begin
  Target := LowerCase(NamePrefix);
  for I := 0 to FFrames.Count - 1 do
    if Pos(Target, FFrames[I].Name) = 1 then
      Exit(I);
  Result := 0;
end;

function QuakeAnglesRotation(const Angles: TVector3): TVector4;
begin
  Result := (QuatFromAxisAngle(Vector3(0, 1, 0), DegToRad(Angles.Y)) *
    QuatFromAxisAngle(Vector3(0, 0, 1), DegToRad(Angles.X)) *
    QuatFromAxisAngle(Vector3(1, 0, 0), DegToRad(Angles.Z))).ToAxisAngle;
end;

type
  TOpacitySetter = class
    Opacity: Single;
    OpaqueMode: TAlphaMode;
    procedure Apply(Node: TX3DNode);
  end;

procedure TOpacitySetter.Apply(Node: TX3DNode);
var
  App: TAppearanceNode;
begin
  App := Node as TAppearanceNode;
  { (the fullbright pixels' own shape is always blended) }
  if (Opacity < 0.999) or (App.X3DName = GlowAppearanceName) then
    App.AlphaMode := amBlend
  else
    App.AlphaMode := OpaqueMode;
  if App.Material is TUnlitMaterialNode then
    TUnlitMaterialNode(App.Material).Transparency := 1 - Opacity;
end;

procedure SetSceneOpacity(const Scene: TCastleScene; const Opacity: Single;
  const OpaqueMode: TAlphaMode);
var
  Setter: TOpacitySetter;
begin
  if (Scene = nil) or (Scene.RootNode = nil) then
    Exit;
  Setter := TOpacitySetter.Create;
  try
    Setter.Opacity := EnsureRange(Opacity, 0, 1);
    Setter.OpaqueMode := OpaqueMode;
    Scene.RootNode.EnumerateNodes(TAppearanceNode, @Setter.Apply, False);
  finally
    Setter.Free;
  end;
end;

{ TQuakeMdlManager }

constructor TQuakeMdlManager.Create;
begin
  inherited Create;
  FCache := TQuakeMdlCache.Create([doOwnsValues]);
end;

destructor TQuakeMdlManager.Destroy;
begin
  FCache.Free;
  inherited Destroy;
end;

function TQuakeMdlManager.GetModel(const APath: String): TQuakeMdl;
var
  NormPath, Key: String;
  Stream: TMemoryStream;
begin
  NormPath := LowerCase(APath);
  Key := ChangeFileExt(ExtractFileName(NormPath), '');
  { The original model of a file a later pak replaces (Pak.PreferOriginal),
    or a mounted mod's, is cached apart, with its own skin images }
  if Pak.VariantTag(NormPath) <> '' then
    Key := Key + '_' + Pak.VariantTag(NormPath);

  if FCache.TryGetValue(Key, Result) then
    Exit;

  Stream := Pak.GetStream(NormPath);
  if Stream = nil then
  begin
    WritelnWarning('QuakeMdl', 'Model "%s" not found in PAK', [NormPath]);
    Exit(nil);
  end;

  try
    Result := TQuakeMdl.Create(Key);
    Result.SourcePath := NormPath;
    if Result.LoadFromStream(Stream) then
    begin
      FCache.Add(Key, Result);
      WritelnLog('QuakeMdl', 'Loaded model "%s": %d frames, %d skins',
        [Key, Result.FrameCount, Result.SkinCount]);
    end else
    begin
      Result.Free;
      Result := nil;
    end;
  finally
    Stream.Free;
  end;
end;

initialization
  MdlManager := TQuakeMdlManager.Create;

finalization
  FreeAndNil(MdlManager);
end.
