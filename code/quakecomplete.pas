{ Tab completion of the console's command names. }
unit QuakeComplete;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Math;

{ Input completed against Names (not case sensitive), the names that start
  with it added to Matches. One match gives the name and a space, several
  their longest common start; no match or a line with a space in it gives
  Input back. }
function CompleteName(const Input: String; const Names, Matches: TStrings): String;

implementation

function CompleteName(const Input: String; const Names, Matches: TStrings): String;
var
  I, Common: Integer;
  Start, First: String;
begin
  Result := Input;
  Matches.Clear;
  Start := LowerCase(Input);
  if (Start = '') or (Pos(' ', Start) > 0) then
    Exit;
  for I := 0 to Names.Count - 1 do
    if Copy(LowerCase(Names[I]), 1, Length(Start)) = Start then
      Matches.Add(Names[I]);
  if Matches.Count = 0 then
    Exit;
  if Matches.Count = 1 then
    Exit(Matches[0] + ' ');
  First := Matches[0];
  Common := Length(First);
  for I := 1 to Matches.Count - 1 do
  begin
    Common := Min(Common, Length(Matches[I]));
    while (Common > 0) and (LowerCase(Copy(Matches[I], 1, Common)) <> LowerCase(Copy(First, 1, Common))) do
      Dec(Common);
  end;
  if Common > Length(Input) then
    Result := Copy(First, 1, Common);
end;

end.
