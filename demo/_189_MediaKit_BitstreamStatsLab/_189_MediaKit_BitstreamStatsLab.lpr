program _189_MediaKit_BitstreamStatsLab;

{ Z-MediaKit demo _189_MediaKit_BitstreamStatsLab. See README in this folder. }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  SysUtils, Interfaces, Forms, LCLProc,
  _189_MediaKit_BitstreamStatsLabForm;

var
  DemoForm: TBitstreamStatsLabForm;

begin
  Application.Initialize;
  Application.Title := 'Z-MediaKit Demo';
  Application.MainFormOnTaskbar := True;
  Application.CreateForm(TBitstreamStatsLabForm, DemoForm);
  DemoForm.Show;
  Application.ProcessMessages;
  if SameText(ParamStr(1), '-smoke') then
    begin
      ExitCode := DemoForm.RunSmoke;
      Halt(ExitCode);
    end;
  Application.Run;
end.