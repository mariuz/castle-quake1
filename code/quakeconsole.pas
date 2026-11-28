{ Quake in-game developer console and cheat commands. }
unit QuakeConsole;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Math,
  CastleVectors, CastleUIControls, CastleControls, CastleKeysMouse, CastleColors,
  CastleRectangles, CastleGLUtils, CastleWindow, CastleComponentSerialize, CastleLog, GameTranslate, QuakeComplete;

type
  TConsoleCommandEvent = procedure(const Cmd, Args: String) of object;

  { Drop-down developer console }
  TQuakeConsole = class(TCastleUserInterface)
  private
    FIsOpen: Boolean;
    FLines: TStringList;
    FHistory: TStringList;
    FHistoryIndex: Integer;
    FInputText: String;
    FOnCommand: TConsoleCommandEvent;
    FHeightFraction: Single;
    { The editor design (data/ui/console.castle-user-interface) }
    FDesign: TCastleUserInterface;
    FPanel: TCastleUserInterface;
    FOutputLabel, FPromptLabel: TCastleLabel;
    FNames: TStringList;
    procedure SyncDesign;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;

    procedure Toggle;
    procedure Open;
    procedure Close;

    { Add text line to console buffer }
    procedure Print(const S: String);

    { The names Tab completes: a view adds the settings commands and its own }
    procedure AddCompletionNames(const Names: array of String);
    { What Tab makes of the input line: the command when one name starts
      with it (and a space), the longest common start of several (which are
      printed), the line itself otherwise or once it has arguments }
    function Complete(const Input: String): String;

    function Press(const Event: TInputPressRelease): Boolean; override;
    procedure Update(const SecondsPassed: Single; var HandleInput: Boolean); override;

    property IsOpen: Boolean read FIsOpen;
    property OnCommand: TConsoleCommandEvent read FOnCommand write FOnCommand;
  end;

implementation

constructor TQuakeConsole.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  FullSize := True;
  FIsOpen := False;
  FLines := TStringList.Create;
  FHistory := TStringList.Create;
  FNames := TStringList.Create;
  FNames.Sorted := True;
  FNames.Duplicates := dupIgnore;
  FHistoryIndex := -1;
  FInputText := '';
  FHeightFraction := 0.45;
  FDesign := UserInterfaceLoad('castle-data:/ui/console.castle-user-interface', Self);
  InsertFront(FDesign);
  FPanel := FindRequiredComponent('Panel') as TCastleUserInterface;
  FOutputLabel := FindRequiredComponent('OutputLabel') as TCastleLabel;
  FPromptLabel := FindRequiredComponent('PromptLabel') as TCastleLabel;
  FPanel.HeightFraction := FHeightFraction;

  Print('Castle Quake Developer Console');
  Print(Tr('Type "help" for a list of available commands.'));
end;

destructor TQuakeConsole.Destroy;
begin
  FLines.Free;
  FHistory.Free;
  FNames.Free;
  inherited Destroy;
end;

procedure TQuakeConsole.Toggle;
begin
  if FIsOpen then
    Close
  else
    Open;
end;

procedure TQuakeConsole.Open;
begin
  FIsOpen := True;
  FInputText := '';
  FHistoryIndex := -1;
end;

procedure TQuakeConsole.Close;
begin
  FIsOpen := False;
end;

procedure TQuakeConsole.Print(const S: String);
begin
  FLines.Add(S);
  while FLines.Count > 100 do
    FLines.Delete(0);
end;

procedure TQuakeConsole.AddCompletionNames(const Names: array of String);
var
  I: Integer;
begin
  for I := 0 to High(Names) do
    if Names[I] <> '' then
      FNames.Add(LowerCase(Names[I]));
end;

function TQuakeConsole.Complete(const Input: String): String;
var
  Matches: TStringList;
  Line: String;
  I: Integer;
begin
  Matches := TStringList.Create;
  try
    Result := CompleteName(Input, FNames, Matches);
    { Several: shown, a few to a line }
    if Matches.Count > 1 then
    begin
      Line := '';
      for I := 0 to Matches.Count - 1 do
      begin
        if Length(Line) + Length(Matches[I]) > 76 then
        begin
          Print(Line);
          Line := '';
        end;
        Line := Line + '  ' + Matches[I];
      end;
      Print(Line);
    end;
    WritelnLog('QuakeConsole', 'Completion of "%s": "%s" (%d of %d names)', [Input, Result, Matches.Count,
      FNames.Count]);
  finally
    Matches.Free;
  end;
end;

function TQuakeConsole.Press(const Event: TInputPressRelease): Boolean;
var
  FullCmd, Cmd, Args: String;
  P: Integer;
begin
  Result := False;
  if not FIsOpen then
  begin
    if Event.IsKey(keyBackQuote) or (Event.KeyString = '~') or (Event.KeyString = '`') then
    begin
      Toggle;
      Exit(True);
    end;
    Exit(False);
  end;

  { Key handling inside console }
  if Event.IsKey(keyBackQuote) or (Event.KeyString = '~') or (Event.KeyString = '`') or Event.IsKey(keyEscape) then
  begin
    Close;
    Exit(True);
  end;

  if Event.IsKey(keyEnter) then
  begin
    FullCmd := Trim(FInputText);
    FInputText := '';
    if FullCmd <> '' then
    begin
      Print('] ' + FullCmd);
      FHistory.Add(FullCmd);
      FHistoryIndex := FHistory.Count;

      P := Pos(' ', FullCmd);
      if P > 0 then
      begin
        Cmd := LowerCase(Copy(FullCmd, 1, P - 1));
        Args := Trim(Copy(FullCmd, P + 1, Length(FullCmd)));
      end else
      begin
        Cmd := LowerCase(FullCmd);
        Args := '';
      end;

      if Assigned(FOnCommand) then
        FOnCommand(Cmd, Args);
    end;
    Exit(True);
  end;

  if Event.IsKey(keyTab) then
  begin
    FInputText := Complete(FInputText);
    Exit(True);
  end;

  if Event.IsKey(keyBackspace) then
  begin
    if Length(FInputText) > 0 then
      Delete(FInputText, Length(FInputText), 1);
    Exit(True);
  end;

  if Event.IsKey(keyArrowUp) then
  begin
    if (FHistory.Count > 0) and (FHistoryIndex > 0) then
    begin
      Dec(FHistoryIndex);
      FInputText := FHistory[FHistoryIndex];
    end;
    Exit(True);
  end;

  if Event.IsKey(keyArrowDown) then
  begin
    if (FHistory.Count > 0) and (FHistoryIndex < FHistory.Count - 1) then
    begin
      Inc(FHistoryIndex);
      FInputText := FHistory[FHistoryIndex];
    end else
    begin
      FHistoryIndex := FHistory.Count;
      FInputText := '';
    end;
    Exit(True);
  end;

  if Event.KeyCharacter <> #0 then
  begin
    if (Event.KeyCharacter >= ' ') and (Event.KeyCharacter <> '`') and (Event.KeyCharacter <> '~') then
      FInputText := FInputText + Event.KeyCharacter;
    Exit(True);
  end;

  Result := True;
end;

procedure TQuakeConsole.SyncDesign;
var
  MaxDisplay, StartIdx, I: Integer;
  LineH: Single;
begin
  FPanel.Exists := FIsOpen;
  if not FIsOpen then
    Exit;
  LineH := FOutputLabel.Font.Height + FOutputLabel.LineSpacing;
  if LineH < 1 then
    LineH := 18;
  MaxDisplay := Max(1, Trunc((FPanel.EffectiveHeight - 50) / LineH));
  StartIdx := Max(0, FLines.Count - MaxDisplay);
  FOutputLabel.Text.Clear;
  for I := StartIdx to FLines.Count - 1 do
    FOutputLabel.Text.Add(FLines[I]);
  FPromptLabel.Caption := '] ' + FInputText + '_';
end;

procedure TQuakeConsole.Update(const SecondsPassed: Single; var HandleInput: Boolean);
begin
  inherited Update(SecondsPassed, HandleInput);
  SyncDesign;
end;

end.
