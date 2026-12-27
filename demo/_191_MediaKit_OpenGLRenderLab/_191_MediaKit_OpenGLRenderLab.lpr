program _191_MediaKit_OpenGLRenderLab;

{ Z-MediaKit demo _191_MediaKit_OpenGLRenderLab.
  LCL OpenGL presenter -> captured TMRaster -> FFmpeg 9.0.2 -> MediaKit MP4. }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  SysUtils, Interfaces, Forms, LCLProc,
  _191_MediaKit_OpenGLRenderLabForm;
{$R *.res}

var
  DemoForm: TOpenGLRenderLabForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'Z-MediaKit Demo';
  Application.MainFormOnTaskbar := True;
  Application.CreateForm(TOpenGLRenderLabForm, DemoForm);
  DemoForm.Show;
  Application.ProcessMessages;
  if SameText(ParamStr(1), '-smoke') then
    begin
      ExitCode := DemoForm.RunSmoke;
      Halt(ExitCode);
    end;
  Application.Run;
end.