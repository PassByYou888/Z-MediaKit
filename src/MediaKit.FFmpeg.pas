{ MediaKit.FFmpeg - FFmpeg 9.0.2 integration layer for Z-MediaKit.

  The Pascal bindings (Z.FFMPEG.*) live in dep/ and wrap the FFmpeg 9.0.2 C ABI
  with run-time loaded shared libraries. This unit gives MediaKit a small,
  stable façade:
    - locating and loading the seven FFmpeg 9.0.2 shared libraries;
    - encoding TMRaster frames through FFmpeg (libx264 / mjpeg) and muxing the
      resulting H.264 elementary stream into MP4 with MediaKit's own muxer;
    - decoding an MP4/MKV/raw stream back to TMRaster frames through FFmpeg.

  The FFmpeg libraries are not bundled in the source repository: download the
  matching prebuilt package from the FFMPEG-9.0.2-ForPascal GitHub Releases
  page, extract it, and point MEDIAKIT_FFMPEG_DIR (or place the libraries in an
  ffmpeg/ folder next to the executable) at its bin directory. }

unit MediaKit.FFmpeg;

{$DEFINE FPC_DELPHI_MODE}
{$I ..\dep\Z.Define.inc}

interface

uses
  SysUtils, Classes, Z.Core, Z.PascalStrings, Z.MemoryStream, Z.MemoryRaster,
  MediaKit.Container.Types, MediaKit.Container,
  Z.FFMPEG, Z.FFMPEG.Writer, Z.FFMPEG.Reader;

const
  MediaKitFFmpegRelease = '9.0.2';
  MediaKitFFmpegEnvDir  = 'MEDIAKIT_FFMPEG_DIR';

type
  { Video encoder backed by Z.FFMPEG.Writer.
    AddFrame accepts any TMRaster (BGRA, any size); the writer converts it to
    the encoder's pixel format. SaveMp4 first writes the raw H.264 stream to a
    temporary file and then muxes it into MP4 with ContainerMuxRawFilesEx. }
  TMediaKitFFmpegEncoder = class
  private
    FWriter: TFFMPEG_Writer;
    FStream: TMS64;
    FCodecName: string;
    FWidth, FHeight, FFPS: Integer;
    FBitrate: Int64;
    FOpen: Boolean;
    FLastError: string;
    procedure ResetEncoder;
    function SaveRawToFile(const AFileName: string): Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    function Open(const ACodecName: string; AWidth, AHeight, AFPS: Integer;
      ABitrate: Int64 = 2000000; AGop: Integer = 0): Boolean;
    function AddFrame(ARaster: TMRaster): Boolean;
    procedure Flush;
    function SaveMp4(const AFileName: string; out AError: string): Boolean;
    function GetEncodedFrames: Integer;
    property IsOpen: Boolean read FOpen;
    property LastError: string read FLastError;
    property EncodedFrames: Integer read GetEncodedFrames;
    property CodecName: string read FCodecName;
    property Width: Integer read FWidth;
    property Height: Integer read FHeight;
    property FPS: Integer read FFPS;
  end;

  { Video decoder backed by Z.FFMPEG.Reader. Sequential ReadFrame returns
    True while a frame was decoded into AOutput (a BGRA TMRaster). }
  TMediaKitFFmpegDecoder = class
  private
    FReader: TFFMPEG_Reader;
    FOpen: Boolean;
    FLastError: string;
    FFileName: string;
  public
    constructor Create;
    destructor Destroy; override;
    function Open(const AFileName: string): Boolean;
    function ReadFrame(AOutput: TMRaster): Boolean;
    procedure Close;
    function GetFrameRate: Double;
    function GetTotalSeconds: Double;
    property IsOpen: Boolean read FOpen;
    property LastError: string read FLastError;
    property FileName: string read FFileName;
    property FrameRate: Double read GetFrameRate;
    property TotalSeconds: Double read GetTotalSeconds;
  end;

{ Search order: explicit ADirectory; MEDIAKIT_FFMPEG_DIR; exe folder;
  exe\ffmpeg; exe\prebuilt\win64; ..\ffmpeg\prebuilt\win64;
  ..\..\ffmpeg\prebuilt\win64; current folder; X:\ffmpeg\prebuilt\win64. }
function MediaKitFFmpegFindDir(out ADirectory: string): Boolean;
function MediaKitFFmpegLoad(const ADirectory: string;
  out AError: string): Boolean;
procedure MediaKitFFmpegUnload;
function MediaKitFFmpegReady: Boolean;
function MediaKitFFmpegVersion: string;
function MediaKitFFmpegLibraryDir: string;
function MediaKitFFmpegMissingCount: Integer;
function MediaKitFFmpegLoadLog: string;

implementation

function HasLibrarySet(const ADirectory: string): Boolean;
var
  LDir: string;
begin
  if ADirectory = '' then
    Exit(False);
  LDir := IncludeTrailingPathDelimiter(ADirectory);
{$IFDEF MSWINDOWS}
  Result := FileExists(LDir + 'avutil-61.dll') and
            FileExists(LDir + 'avcodec-63.dll') and
            FileExists(LDir + 'avformat-63.dll');
{$ELSE}
  Result := (FileExists(LDir + 'libavutil.so.61') or
             FileExists(LDir + 'libavutil.so')) and
            (FileExists(LDir + 'libavcodec.so.63') or
             FileExists(LDir + 'libavcodec.so')) and
            (FileExists(LDir + 'libavformat.so.63') or
             FileExists(LDir + 'libavformat.so'));
{$ENDIF}
end;

function MediaKitFFmpegFindDir(out ADirectory: string): Boolean;
var
  LExeDir, LEnv, LCur: string;
  LCandidates: array[0..8] of string;
  I: Integer;
begin
  ADirectory := '';
  LExeDir := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0)));
  LEnv := GetEnvironmentVariable(MediaKitFFmpegEnvDir);
  LCur := IncludeTrailingPathDelimiter(GetCurrentDir);
  LCandidates[0] := LEnv;
  LCandidates[1] := LExeDir;
  LCandidates[2] := LExeDir + 'ffmpeg';
  LCandidates[3] := LExeDir + 'prebuilt' + PathDelim + 'win64';
  LCandidates[4] := LExeDir + '..' + PathDelim + 'ffmpeg' + PathDelim + 'prebuilt' + PathDelim + 'win64';
  LCandidates[5] := LExeDir + '..' + PathDelim + '..' + PathDelim + 'ffmpeg' + PathDelim + 'prebuilt' + PathDelim + 'win64';
  LCandidates[6] := LCur;
  LCandidates[7] := LCur + 'ffmpeg';
  LCandidates[8] := 'X:\ffmpeg\prebuilt\win64';
  for I := Low(LCandidates) to High(LCandidates) do
    if HasLibrarySet(LCandidates[I]) then
      begin
        ADirectory := ExcludeTrailingPathDelimiter(ExpandFileName(LCandidates[I]));
        Exit(True);
      end;
  Result := False;
end;

function MediaKitFFmpegLoad(const ADirectory: string;
  out AError: string): Boolean;
var
  LDir: string;
begin
  Result := False;
  AError := '';
  LDir := ADirectory;
  if (LDir = '') and (not MediaKitFFmpegFindDir(LDir)) then
    begin
      AError := 'FFmpeg 9.0.2 libraries not found (install a prebuilt package and set ' +
        MediaKitFFmpegEnvDir + ')';
      Exit;
    end;
  if not HasLibrarySet(LDir) then
    begin
      AError := 'FFmpeg 9.0.2 libraries are incomplete in ' + LDir;
      Exit;
    end;
  try
    // Z.FFMPEG.pas initialisation loads from PATH/exe dir; this second call
    // selects the explicit directory and reports per-library failures.
    Result := Load_ffmpeg(LDir) and FFMPEGOK;
    if not Result then
      begin
        AError := 'Load_ffmpeg failed for ' + LDir;
        if FFmpeg_Load_Log <> nil then
          AError := AError + ': ' + StringReplace(Trim(FFmpeg_Load_Log.Text),
            sLineBreak, '; ', [rfReplaceAll]);
      end;
  except
    on E: Exception do
      begin
        Result := False;
        AError := E.ClassName + ': ' + E.Message;
      end;
  end;
end;

procedure MediaKitFFmpegUnload;
begin
  try
    Free_ffmpeg;
  except
  end;
end;

function MediaKitFFmpegReady: Boolean;
begin
  try
    Result := FFMPEGOK;
  except
    Result := False;
  end;
end;

function MediaKitFFmpegVersion: string;
var
  S: AnsiString;
begin
  Result := MediaKitFFmpegRelease;
  if MediaKitFFmpegReady and Assigned(av_version_info) then
    try
      S := av_version_info();
      if S <> '' then
        Result := string(S);
    except
    end;
end;

function MediaKitFFmpegLibraryDir: string;
begin
  Result := FFmpeg_Library_Path;
end;

function MediaKitFFmpegMissingCount: Integer;
begin
  if FFmpeg_Missing_Functions <> nil then
    Result := FFmpeg_Missing_Functions.Count
  else
    Result := 0;
end;

function MediaKitFFmpegLoadLog: string;
begin
  if FFmpeg_Load_Log <> nil then
    Result := FFmpeg_Load_Log.Text
  else
    Result := '';
end;

{ --- TMediaKitFFmpegEncoder --- }

constructor TMediaKitFFmpegEncoder.Create;
begin
  inherited Create;
  FStream := nil;
  FWriter := nil;
  FOpen := False;
  FLastError := '';
end;

destructor TMediaKitFFmpegEncoder.Destroy;
begin
  ResetEncoder;
  inherited Destroy;
end;

procedure TMediaKitFFmpegEncoder.ResetEncoder;
begin
  FOpen := False;
  if FWriter <> nil then
    begin
      try
        FWriter.CloseCodec;
      except
      end;
      DisposeObject(FWriter);
      FWriter := nil;
    end;
  if FStream <> nil then
    begin
      DisposeObject(FStream);
      FStream := nil;
    end;
end;

function TMediaKitFFmpegEncoder.Open(const ACodecName: string;
  AWidth, AHeight, AFPS: Integer; ABitrate: Int64; AGop: Integer): Boolean;
var
  LGop: Integer;
begin
  Result := False;
  FLastError := '';
  if (AWidth <= 0) or (AHeight <= 0) or (AFPS <= 0) then
    begin
      FLastError := 'invalid video geometry or frame rate';
      Exit;
    end;
  if not MediaKitFFmpegReady then
    begin
      FLastError := 'FFmpeg 9.0.2 libraries are not loaded';
      Exit;
    end;
  ResetEncoder;
  FCodecName := ACodecName;
  FWidth := AWidth;
  FHeight := AHeight;
  FFPS := AFPS;
  FBitrate := ABitrate;
  LGop := AGop;
  if LGop <= 0 then
    LGop := AFPS * 2;
  try
    FStream := TMS64.CustomCreate(1 shl 20);
    FWriter := TFFMPEG_Writer.Create(FStream);
    FWriter.GPU := False;
    FWriter.AutoFreeOutput := False;
    if not FWriter.OpenCodec(TPascalString(ACodecName), AWidth, AHeight, AFPS, LGop, 0, ABitrate) then
      begin
        FLastError := 'OpenCodec(' + ACodecName + ') failed';
        ResetEncoder;
        Exit;
      end;
    FOpen := True;
    Result := True;
  except
    on E: Exception do
      begin
        FLastError := E.ClassName + ': ' + E.Message;
        ResetEncoder;
      end;
  end;
end;

function TMediaKitFFmpegEncoder.AddFrame(ARaster: TMRaster): Boolean;
begin
  Result := False;
  if (not FOpen) or (FWriter = nil) or (ARaster = nil) then
    begin
      FLastError := 'encoder is not open or frame is nil';
      Exit;
    end;
  try
    Result := FWriter.EncodeRaster(ARaster);
    if not Result then
      FLastError := 'EncodeRaster failed at frame ' + IntToStr(FWriter.EncodeNum);
  except
    on E: Exception do
      begin
        Result := False;
        FLastError := E.ClassName + ': ' + E.Message;
      end;
  end;
end;

procedure TMediaKitFFmpegEncoder.Flush;
begin
  if FOpen and (FWriter <> nil) then
    try
      FWriter.Flush;
    except
      on E: Exception do
        FLastError := E.ClassName + ': ' + E.Message;
    end;
end;

function TMediaKitFFmpegEncoder.GetEncodedFrames: Integer;
begin
  if FWriter <> nil then
    Result := FWriter.EncodeNum
  else
    Result := 0;
end;

function TMediaKitFFmpegEncoder.SaveRawToFile(const AFileName: string): Boolean;
begin
  Result := False;
  if (FStream = nil) or (FStream.Size <= 0) then
    begin
      FLastError := 'no encoded bytes to save';
      Exit;
    end;
  try
    DeleteFile(AFileName);
    FStream.SaveToFile(AFileName);
    Result := FileExists(AFileName) and (FStream.Size > 0);
  except
    on E: Exception do
      begin
        Result := False;
        FLastError := E.ClassName + ': ' + E.Message;
      end;
  end;
end;

function TMediaKitFFmpegEncoder.SaveMp4(const AFileName: string;
  out AError: string): Boolean;
var
  LTmp: string;
begin
  Result := False;
  AError := '';
  if not FOpen then
    begin
      AError := 'encoder is not open';
      Exit;
    end;
  Flush;
  LTmp := ChangeFileExt(AFileName, '') + '.ffmpeg.h264.tmp';
  if not SaveRawToFile(LTmp) then
    begin
      AError := FLastError;
      Exit;
    end;
  try
    DeleteFile(AFileName);
    Result := ContainerMuxRawFilesEx(cfMP4, LTmp, '', AFileName,
      FFPS, 1, ckUnknown, AError);
  finally
    DeleteFile(LTmp);
  end;
  if not Result then
    FLastError := AError;
end;

{ --- TMediaKitFFmpegDecoder --- }

constructor TMediaKitFFmpegDecoder.Create;
begin
  inherited Create;
  FReader := nil;
  FOpen := False;
  FLastError := '';
  FFileName := '';
end;

destructor TMediaKitFFmpegDecoder.Destroy;
begin
  Close;
  inherited Destroy;
end;

function TMediaKitFFmpegDecoder.Open(const AFileName: string): Boolean;
begin
  Result := False;
  Close;
  FLastError := '';
  if not FileExists(AFileName) then
    begin
      FLastError := 'file not found: ' + AFileName;
      Exit;
    end;
  if not MediaKitFFmpegReady then
    begin
      FLastError := 'FFmpeg 9.0.2 libraries are not loaded';
      Exit;
    end;
  try
    FReader := TFFMPEG_Reader.Create(TPascalString(AFileName), False);
    FFileName := AFileName;
    FOpen := True;
    Result := True;
  except
    on E: Exception do
      begin
        FLastError := E.ClassName + ': ' + E.Message;
        FReader := nil;
        FOpen := False;
      end;
  end;
end;

function TMediaKitFFmpegDecoder.ReadFrame(AOutput: TMRaster): Boolean;
begin
  Result := False;
  if (not FOpen) or (FReader = nil) or (AOutput = nil) then
    Exit;
  try
    Result := FReader.ReadFrame(AOutput, False);
  except
    on E: Exception do
      begin
        Result := False;
        FLastError := E.ClassName + ': ' + E.Message;
      end;
  end;
end;

procedure TMediaKitFFmpegDecoder.Close;
begin
  FOpen := False;
  if FReader <> nil then
    begin
      try
        FReader.CloseVideo;
      except
      end;
      DisposeObject(FReader);
      FReader := nil;
    end;
end;

function TMediaKitFFmpegDecoder.GetFrameRate: Double;
begin
  if (FOpen) and (FReader <> nil) then
    Result := FReader.PSF
  else
    Result := 0;
end;

function TMediaKitFFmpegDecoder.GetTotalSeconds: Double;
begin
  if (FOpen) and (FReader <> nil) then
    Result := FReader.Total
  else
    Result := 0;
end;

end.