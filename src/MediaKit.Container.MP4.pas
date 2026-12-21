unit MediaKit.Container.MP4;

{ ISO Base Media File Format (MP4) muxer and demuxer for Z.Container.

  Writer layout: ftyp, large-size mdat (samples are appended as they arrive),
  then moov at Finish. Supported sample entries:
    video H.264 -> avc1 + avcC + length-prefixed NAL samples
    video H.265 -> hvc1 + hvcC + length-prefixed NAL samples
    audio MP3   -> mp4a + esds (objectTypeIndication 0x6B) + MP3 frames
  Samples can be interleaved in any order; each sample is stored as its own
  chunk, so stsc is a single (1,1,1) entry and stco/co64 lists every sample.
  This keeps the writer simple and makes arbitrary interleaving legal. }

{$DEFINE FPC_DELPHI_MODE}
{$I ..\dep\Z.Define.inc}
{$POINTERMATH ON}

interface

uses
  SysUtils, Classes, Math, Z.Core,
  MediaKit.Container.Types, MediaKit.Container.Codec, MediaKit.Container.Base;

type
  TMP4Writer = class(TContainerWriterBase)
  private
    FSamples: array[0..1] of TContainerWriteSampleArray;
    FMdatStart: Int64;
    FMdatDataStart: Int64;
    function BuildMoov(out AMoov: TBytes): Boolean;
  protected
    function DoBeginFile: Boolean; override;
    function DoAddSample(ATrack: Integer; AData: PByte; ASize: Int64;
      APTS, ADuration: Int64; AKey: Boolean): Boolean; override;
    function DoFinish: Boolean; override;
  public
    { Public configuration/sample API is inherited from TContainerWriterBase. }
  end;

  TMP4Reader = class(TContainerReaderBase)
  private
    type
      TReadTrack = record
        Info: TContainerTrackInfo;
        Samples: TContainerSampleArray;
      end;
  private
    FStream: TCore_Stream;
    FOwnsStream: Boolean;
    FTracks: array of TReadTrack;
    FSampleBuf: PByte;
    FSampleCap: Int64;
    function ParseMoov(const AData: TBytes; AStart, AEnd: Integer): Boolean;
    function ParseTrak(const AData: TBytes; AStart, AEnd: Integer): Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    function OpenFile(const AFileName: string): Boolean; override;
    function OpenStream(AStream: TCore_Stream;
      AOwnStream: Boolean = False): Boolean; override;
    procedure Close; override;
    function GetTrackCount: Integer; override;
    function TrackInfo(AIndex: Integer): TContainerTrackInfo; override;
    function SampleCount(ATrackIndex: Integer): Int64; override;
    function SampleInfo(ATrackIndex: Integer;
      ASampleIndex: Int64): TContainerSample; override;
    function ReadSample(ATrackIndex: Integer; ASampleIndex: Int64;
      out AData: PByte; out ASize: Int64): Boolean; override;
  end;

implementation

procedure AppendBox(ADst: TByteBuffer; const AFourCC: string; APayload: TByteBuffer);
var
  sz: LongWord;
begin
  if APayload = nil then
    sz := 8
  else
    sz := LongWord(8 + APayload.Size);
  ADst.AddUInt32(sz);
  ADst.AddFourCC(AFourCC);
  if (APayload <> nil) and (APayload.Size > 0) then
    ADst.AddBuffer(APayload);
end;

procedure AppendEmptyBox(ADst: TByteBuffer; const AFourCC: string);
begin
  ADst.AddUInt32(8);
  ADst.AddFourCC(AFourCC);
end;

function WriteBoxToStream(AStream: TCore_Stream; const AFourCC: string;
  APayload: TByteBuffer): Boolean;
var
  hdr: TByteBuffer;
begin
  hdr := TByteBuffer.Create;
  try
    hdr.AddUInt32(LongWord(8 + APayload.Size));
    hdr.AddFourCC(AFourCC);
    Result := StreamWriteBytes(AStream, hdr.ToBytes) and
      StreamWriteBytes(AStream, APayload.ToBytes);
  finally
    hdr.Free;
  end;
end;

procedure AppendIdentityMatrix(ADst: TByteBuffer);
begin
  ADst.AddInt32($00010000);
  ADst.AddInt32(0);
  ADst.AddInt32(0);
  ADst.AddInt32(0);
  ADst.AddInt32($00010000);
  ADst.AddInt32(0);
  ADst.AddInt32(0);
  ADst.AddInt32(0);
  ADst.AddInt32($40000000);
end;

procedure AppendDinf(ADst: TByteBuffer);
var
  urlBox, drefPayload, drefBox, dinfPayload: TByteBuffer;
begin
  urlBox := TByteBuffer.Create;
  drefPayload := TByteBuffer.Create;
  drefBox := TByteBuffer.Create;
  dinfPayload := TByteBuffer.Create;
  try
    urlBox.AddUInt32(1); { flags = 1: self-contained }
    AppendBox(drefPayload, 'url ', urlBox);
    { dref fullbox header must precede its child }
    drefBox.AddUInt32(0); { version/flags }
    drefBox.AddUInt32(1); { entry_count }
    drefBox.AddBuffer(drefPayload);
    AppendBox(dinfPayload, 'dref', drefBox);
    AppendBox(ADst, 'dinf', dinfPayload);
  finally
    urlBox.Free;
    drefPayload.Free;
    drefBox.Free;
    dinfPayload.Free;
  end;
end;

function FourCCToString(const AData: TBytes; AOffset: Integer): string;
var
  i: Integer;
begin
  Result := '';
  for i := 0 to 3 do
    if AOffset + i < Length(AData) then
      Result := Result + Chr(AData[AOffset + i]);
end;

function ReadBoxHeaderAt(const AData: TBytes; AStart, AEnd: Integer;
  out AFourCC: string; out APayloadStart, ABoxEnd: Integer): Boolean;
var
  sz: UInt64;
  hdr: Integer;
begin
  Result := False;
  AFourCC := '';
  APayloadStart := AStart;
  ABoxEnd := AStart;
  if AStart + 8 > AEnd then
    Exit;
  sz := ReadU32BE(AData, AStart);
  AFourCC := FourCCToString(AData, AStart + 4);
  hdr := 8;
  if sz = 1 then
    begin
      if AStart + 16 > AEnd then
        Exit;
      sz := ReadU64BE(AData, AStart + 8);
      hdr := 16;
    end
  else if sz = 0 then
    sz := UInt64(AEnd - AStart);
  if (sz < UInt64(hdr)) or (UInt64(AStart) + sz > UInt64(AEnd)) then
    Exit;
  APayloadStart := AStart + hdr;
  ABoxEnd := AStart + Integer(sz);
  Result := True;
end;

function FourCDAsU32(const S: string): LongWord;
var
  i: Integer;
begin
  Result := 0;
  for i := 1 to 4 do
    if i <= Length(S) then
      Result := (Result shl 8) or LongWord(Ord(S[i]))
    else
      Result := Result shl 8;
end;

function RoundDiv(AValue, ADiv: Int64): Int64;
begin
  if ADiv <= 0 then
    Result := 0
  else
    Result := (AValue + ADiv div 2) div ADiv;
end;

{ -------------------------------------------------------------------------- }
{ TMP4Writer                                                                  }
{ -------------------------------------------------------------------------- }

function TMP4Writer.DoBeginFile: Boolean;
var
  ftyp: TByteBuffer;
  hdr: TBytes;
begin
  Result := False;
  if FStream = nil then
    begin
      FLastError := 'output stream is nil';
      Exit;
    end;
  try
    FStream.Position := 0;
    ftyp := TByteBuffer.Create;
    try
      ftyp.AddFourCC('isom');
      ftyp.AddUInt32($00000200);
      ftyp.AddFourCC('isom');
      ftyp.AddFourCC('iso2');
      ftyp.AddFourCC('mp41');
      if not WriteBoxToStream(FStream, 'ftyp', ftyp) then
        begin
          FLastError := 'failed to write ftyp';
          Exit;
        end;
    finally
      ftyp.Free;
    end;
    FMdatStart := FStream.Position;
    SetLength(hdr, 16);
    WriteU32BE(hdr, 0, 1); { largesize mdat }
    hdr[4] := Ord('m'); hdr[5] := Ord('d'); hdr[6] := Ord('a'); hdr[7] := Ord('t');
    WriteU64BE(hdr, 8, 0); { patched at DoFinish }
    if not StreamWriteBytes(FStream, hdr) then
      begin
        FLastError := 'failed to write mdat header';
        Exit;
      end;
    FMdatDataStart := FStream.Position;
    Result := True;
  except
    on E: Core_Exception do
      begin
        FLastError := 'MP4 write error: ' + E.Message;
        Result := False;
      end;
  end;
end;

function TMP4Writer.DoAddSample(ATrack: Integer; AData: PByte; ASize: Int64;
  APTS, ADuration: Int64; AKey: Boolean): Boolean;
var
  sr: TContainerWriteSample;
  idx: Integer;
begin
  Result := False;
  try
    sr.Offset := FStream.Position;
    sr.Size := ASize;
    sr.PTS := APTS;
    sr.Duration := ADuration;
    sr.IsKey := AKey;
    if (ASize > 0) and not StreamWriteData(FStream, AData^, ASize) then
      begin
        FLastError := 'failed to write sample payload';
        Exit;
      end;
    idx := Length(FSamples[ATrack]);
    SetLength(FSamples[ATrack], idx + 1);
    FSamples[ATrack][idx] := sr;
    Result := True;
  except
    on E: Core_Exception do
      begin
        FLastError := 'MP4 write error: ' + E.Message;
        Result := False;
      end;
  end;
end;

function TMP4Writer.BuildMoov(out AMoov: TBytes): Boolean;
var
  moovPayload, mvhd, tkhd, mdhd, hdlr, minf, stbl, stsd, stts, sttsPairs,
    stsc, stsz, stco, stss, entry, vmhd, smhd, mdia, trak,
    moovBox: TByteBuffer;
  i, j, j2, trackIdx, count, runCount: Integer;
  movieTimescale, movieDur: Int64;
  tr: ^TContainerWriteTrack;
  samples: TContainerWriteSampleArray;
  durMs: Int64;
  useCo64: Boolean;
  lastDur: Int64;
  allKey: Boolean;
begin
  Result := False;
  AMoov := nil;
  movieTimescale := 1000;
  movieDur := 0;
  for i := 0 to 1 do
    if FTracks[i].Present and (Length(FSamples[i]) > 0) then
      begin
        durMs := RoundDiv(FTracks[i].EndPTS * movieTimescale, FTracks[i].Timescale);
        if durMs > movieDur then
          movieDur := durMs;
      end;
  moovPayload := TByteBuffer.Create;
  try
    { mvhd }
    mvhd := TByteBuffer.Create;
    try
      mvhd.AddUInt32(0); { version/flags }
      mvhd.AddUInt32(0); { creation }
      mvhd.AddUInt32(0); { modification }
      mvhd.AddUInt32(LongWord(movieTimescale));
      mvhd.AddUInt32(LongWord(movieDur));
      mvhd.AddUInt32($00010000); { rate 1.0 }
      mvhd.AddUInt16($0100); { volume 1.0 }
      mvhd.AddUInt16(0); { reserved }
      mvhd.AddZeros(8);
      AppendIdentityMatrix(mvhd);
      mvhd.AddZeros(24); { pre_defined[6] }
      mvhd.AddUInt32(LongWord(Max(2, (Ord(FTracks[0].Present) + Ord(FTracks[1].Present)) + 1)));
      AppendBox(moovPayload, 'mvhd', mvhd);
    finally
      mvhd.Free;
    end;

    for trackIdx := 0 to 1 do
      begin
        tr := @FTracks[trackIdx];
        samples := FSamples[trackIdx];
        if (not tr.Present) or (Length(samples) = 0) then
          Continue;
        if tr.TrackID <= 0 then
          begin
            FLastError := 'internal track id error';
            Exit;
          end;
        { build stbl children }
        stbl := TByteBuffer.Create;
        vmhd := TByteBuffer.Create;
        smhd := TByteBuffer.Create;
        minf := TByteBuffer.Create;
        mdia := TByteBuffer.Create;
        mdhd := TByteBuffer.Create;
        hdlr := TByteBuffer.Create;
        tkhd := TByteBuffer.Create;
        trak := TByteBuffer.Create;
        stsd := TByteBuffer.Create;
        entry := TByteBuffer.Create;
        stts := TByteBuffer.Create;
        sttsPairs := TByteBuffer.Create;
        stsc := TByteBuffer.Create;
        stsz := TByteBuffer.Create;
        stco := TByteBuffer.Create;
        stss := TByteBuffer.Create;
        try
          { sample entry + stsd: codec classes own the sample entry syntax. }
          stsd.AddUInt32(0); { version/flags }
          stsd.AddUInt32(1); { entry_count }
          entry.AddBytes(tr.CodecClass.BuildMP4SampleEntry(tr.Width, tr.Height,
            tr.SampleRate, tr.Channels, tr.BitrateKbps, tr.CodecPrivate));
          AppendBox(stsd, tr.CodecClass.Mp4SampleEntryFourCC, entry);
          AppendBox(stbl, 'stsd', stsd);

          { stts: version/flags, entry_count, then run-length pairs }
          count := 0;
          runCount := Length(samples);
          i := 0;
          while i < runCount do
            begin
              lastDur := samples[i].Duration;
              j := i + 1;
              while (j < runCount) and (samples[j].Duration = lastDur) do
                Inc(j);
              Inc(count);
              sttsPairs.AddUInt32(LongWord(j - i));
              sttsPairs.AddUInt32(LongWord(lastDur));
              i := j;
            end;
          stts.AddUInt32(0);
          stts.AddUInt32(LongWord(count));
          stts.AddBuffer(sttsPairs);
          AppendBox(stbl, 'stts', stts);

          { stsc: one entry - every chunk carries exactly one sample }
          stsc.AddUInt32(0);
          stsc.AddUInt32(1);
          stsc.AddUInt32(1);
          stsc.AddUInt32(1);
          stsc.AddUInt32(1);
          AppendBox(stbl, 'stsc', stsc);

          { stsz: per-sample sizes }
          stsz.AddUInt32(0);
          stsz.AddUInt32(0);
          stsz.AddUInt32(LongWord(Length(samples)));
          useCo64 := False;
          allKey := True;
          for i := 0 to Length(samples) - 1 do
            begin
              if samples[i].Size > $FFFFFFFF then
                begin
                  FLastError := 'sample too large for MP4 stsz';
                  Exit;
                end;
              stsz.AddUInt32(LongWord(samples[i].Size));
              if samples[i].Offset > $FFFFFFFF then
                useCo64 := True;
              if not samples[i].IsKey then
                allKey := False;
            end;
          AppendBox(stbl, 'stsz', stsz);

          { stco / co64: one chunk offset per sample }
          if useCo64 then
            begin
              stco.AddUInt32(0);
              stco.AddUInt32(LongWord(Length(samples)));
              for i := 0 to Length(samples) - 1 do
                stco.AddUInt64(UInt64(samples[i].Offset));
              AppendBox(stbl, 'co64', stco);
            end
          else
            begin
              stco.AddUInt32(0);
              stco.AddUInt32(LongWord(Length(samples)));
              for i := 0 to Length(samples) - 1 do
                stco.AddUInt32(LongWord(samples[i].Offset));
              AppendBox(stbl, 'stco', stco);
            end;

          { stss only when some samples are non-sync }
          if not allKey then
            begin
              stss.AddUInt32(0);
              count := 0;
              for i := 0 to Length(samples) - 1 do
                if samples[i].IsKey then
                  Inc(count);
              stss.AddUInt32(LongWord(count));
              for i := 0 to Length(samples) - 1 do
                if samples[i].IsKey then
                  stss.AddUInt32(LongWord(i + 1));
              AppendBox(stbl, 'stss', stss);
            end;

          { minf }
          if tr.Kind = tkVideo then
            begin
              vmhd.AddUInt32(1); { version/flags: flags=1 }
              vmhd.AddUInt16(0); { graphicsmode }
              vmhd.AddZeros(6);  { opcolor[3] }
              AppendBox(minf, 'vmhd', vmhd);
            end
          else
            begin
              smhd.AddUInt32(0);
              smhd.AddUInt16(0); { balance }
              smhd.AddUInt16(0); { reserved }
              AppendBox(minf, 'smhd', smhd);
            end;
          { dinf + stbl }
          AppendDinf(minf);
          AppendBox(minf, 'stbl', stbl);

          { mdhd version 0 }
          mdhd.AddUInt32(0);
          mdhd.AddUInt32(0);
          mdhd.AddUInt32(0);
          mdhd.AddUInt32(LongWord(tr.Timescale));
          if tr.EndPTS > $FFFFFFFF then
            begin
              FLastError := 'track duration exceeds MP4 version-0 limit';
              Exit;
            end;
          mdhd.AddUInt32(LongWord(tr.EndPTS));
          mdhd.AddUInt16($55C4); { language 'und' }
          mdhd.AddUInt16(0);
          AppendBox(mdia, 'mdhd', mdhd);

          hdlr.AddUInt32(0);
          hdlr.AddUInt32(0);
          if tr.Kind = tkVideo then
            hdlr.AddFourCC('vide')
          else
            hdlr.AddFourCC('soun');
          hdlr.AddZeros(12);
          if tr.Kind = tkVideo then
            hdlr.AddAnsiString('VideoHandler')
          else
            hdlr.AddAnsiString('SoundHandler');
          hdlr.AddByte(0);
          AppendBox(mdia, 'hdlr', hdlr);
          AppendBox(mdia, 'minf', minf);

          { tkhd }
          tkhd.AddUInt32($00000003); { version 0, flags enabled|in_movie }
          tkhd.AddUInt32(0); { creation }
          tkhd.AddUInt32(0); { modification }
          tkhd.AddUInt32(LongWord(tr.TrackID));
          tkhd.AddUInt32(0); { reserved }
          tkhd.AddUInt32(LongWord(movieDur));
          tkhd.AddZeros(8);
          tkhd.AddInt16(0); { layer }
          tkhd.AddInt16(0); { alternate_group }
          if tr.Kind = tkAudio then
            tkhd.AddUInt16($0100)
          else
            tkhd.AddUInt16(0);
          tkhd.AddInt16(0);
          AppendIdentityMatrix(tkhd);
          if tr.Kind = tkVideo then
            begin
              tkhd.AddUInt32(LongWord(tr.Width) shl 16);
              tkhd.AddUInt32(LongWord(tr.Height) shl 16);
            end
          else
            begin
              tkhd.AddUInt32(0);
              tkhd.AddUInt32(0);
            end;
          AppendBox(trak, 'tkhd', tkhd);
          AppendBox(trak, 'mdia', mdia);
          AppendBox(moovPayload, 'trak', trak);
        finally
          stbl.Free; vmhd.Free; smhd.Free; minf.Free; mdia.Free;
          mdhd.Free; hdlr.Free; tkhd.Free; trak.Free; stsd.Free; entry.Free;
          stts.Free; sttsPairs.Free; stsc.Free; stsz.Free; stco.Free; stss.Free;
        end;
      end;

    moovBox := TByteBuffer.Create;
    try
      AppendBox(moovBox, 'moov', moovPayload);
      AMoov := moovBox.ToBytes;
    finally
      moovBox.Free;
    end;
    Result := True;
  finally
    moovPayload.Free;
  end;
end;

function TMP4Writer.DoFinish: Boolean;
var
  moov, sizeBytes: TBytes;
  mdatSize, savedPos: Int64;
begin
  Result := False;
  if not EnsureBegun then
    Exit;
  try
    mdatSize := FStream.Position - FMdatStart;
    savedPos := FStream.Position;
    FStream.Position := FMdatStart + 8;
    SetLength(sizeBytes, 8);
    WriteU64BE(sizeBytes, 0, UInt64(mdatSize));
    if not StreamWriteBytes(FStream, sizeBytes) then
      begin
        FLastError := 'failed to patch mdat size';
        Exit;
      end;
    FStream.Position := savedPos;
    if not BuildMoov(moov) then
      Exit;
    if not StreamWriteBytes(FStream, moov) then
      begin
        FLastError := 'failed to write moov';
        Exit;
      end;
    Result := True;
  except
    on E: Core_Exception do
      begin
        FLastError := 'MP4 finalize error: ' + E.Message;
        Result := False;
      end;
  end;
end;

{ -------------------------------------------------------------------------- }
{ TMP4Reader                                                                  }
{ -------------------------------------------------------------------------- }

constructor TMP4Reader.Create;
begin
  inherited Create;
  FStream := nil;
  FOwnsStream := False;
  FOpened := False;
  FLastError := '';
  FTracks := nil;
  FSampleBuf := nil;
  FSampleCap := 0;
end;

destructor TMP4Reader.Destroy;
begin
  Close;
  inherited Destroy;
end;

procedure TMP4Reader.Close;
begin
  if FOwnsStream and (FStream <> nil) then
    FStream.Free;
  FStream := nil;
  FOwnsStream := False;
  FOpened := False;
  FTracks := nil;
  if FSampleBuf <> nil then
    FreeMem(FSampleBuf);
  FSampleBuf := nil;
  FSampleCap := 0;
end;

function TMP4Reader.GetTrackCount: Integer;
begin
  Result := Length(FTracks);
end;

function TMP4Reader.TrackInfo(AIndex: Integer): TContainerTrackInfo;
begin
  if (AIndex >= 0) and (AIndex < Length(FTracks)) then
    Result := FTracks[AIndex].Info
  else
    FillChar(Result, SizeOf(Result), 0);
end;

function TMP4Reader.SampleCount(ATrackIndex: Integer): Int64;
begin
  if (ATrackIndex >= 0) and (ATrackIndex < Length(FTracks)) then
    Result := Length(FTracks[ATrackIndex].Samples)
  else
    Result := 0;
end;

function TMP4Reader.SampleInfo(ATrackIndex: Integer;
  ASampleIndex: Int64): TContainerSample;
begin
  if (ATrackIndex >= 0) and (ATrackIndex < Length(FTracks)) and
    (ASampleIndex >= 0) and (ASampleIndex < Length(FTracks[ATrackIndex].Samples)) then
    Result := FTracks[ATrackIndex].Samples[ASampleIndex]
  else
    FillChar(Result, SizeOf(Result), 0);
end;

function TMP4Reader.ReadSample(ATrackIndex: Integer; ASampleIndex: Int64;
  out AData: PByte; out ASize: Int64): Boolean;
var
  s: TContainerSample;
begin
  Result := False;
  AData := nil;
  ASize := 0;
  if not FOpened or (FStream = nil) then
    begin
      FLastError := 'MP4 reader is not open';
      Exit;
    end;
  if (ATrackIndex < 0) or (ATrackIndex >= Length(FTracks)) or
    (ASampleIndex < 0) or (ASampleIndex >= Length(FTracks[ATrackIndex].Samples)) then
    begin
      FLastError := 'MP4 sample index out of range';
      Exit;
    end;
  s := FTracks[ATrackIndex].Samples[ASampleIndex];
  if s.Size <= 0 then
    begin
      Result := True;
      Exit;
    end;
  if s.Size > High(Integer) then
    begin
      FLastError := 'MP4 sample is too large for an in-memory view';
      Exit;
    end;
  try
    if s.Size > FSampleCap then
      begin
        ReallocMem(FSampleBuf, s.Size);
        FSampleCap := s.Size;
      end;
    FStream.Position := s.Offset;
    if not StreamReadExact(FStream, FSampleBuf^, s.Size) then
      begin
        FLastError := 'failed to read MP4 sample payload';
        Exit;
      end;
    AData := FSampleBuf;
    ASize := s.Size;
    Result := True;
  except
    on E: Core_Exception do
      begin
        FLastError := 'MP4 read error: ' + E.Message;
        Result := False;
      end;
  end;
end;

function TMP4Reader.OpenFile(const AFileName: string): Boolean;
var
  fs: TCore_FileStream;
begin
  Result := False;
  Close;
  FLastError := '';
  if not FileExists(AFileName) then
    begin
      FLastError := 'MP4 file not found: ' + AFileName;
      Exit;
    end;
  try
    fs := TCore_FileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
  except
    on E: Core_Exception do
      begin
        FLastError := 'MP4 open error: ' + E.Message;
        Exit;
      end;
  end;
  { OpenStream takes ownership of fs and frees it on failure. }
  Result := OpenStream(fs, True);
end;

function TMP4Reader.OpenStream(AStream: TCore_Stream;
  AOwnStream: Boolean): Boolean;
var
  fileSize, pos, payloadSize: Int64;
  hdr: TBytes;
  sz32: LongWord;
  sz64: UInt64;
  typ: string;
  hdrLen: Integer;
  moov, data: TBytes;
begin
  Result := False;
  Close;
  FLastError := '';
  if AStream = nil then
    begin
      FLastError := 'MP4 stream is nil';
      Exit;
    end;
  FStream := AStream;
  FOwnsStream := AOwnStream;
  try
    fileSize := AStream.Size;
    pos := 0;
    moov := nil;
    while pos + 8 <= fileSize do
      begin
        AStream.Position := pos;
        if not StreamReadBytes(AStream, 8, hdr) then
          Break;
        sz32 := ReadU32BE(hdr, 0);
        typ := FourCCToString(hdr, 4);
        hdrLen := 8;
        if sz32 = 1 then
          begin
            if not StreamReadBytes(AStream, 8, data) then
              Break;
            sz64 := ReadU64BE(data, 0);
            hdrLen := 16;
            payloadSize := Int64(sz64) - 16;
          end
        else if sz32 = 0 then
          payloadSize := fileSize - pos - 8
        else
          payloadSize := Int64(sz32) - 8;
        if payloadSize < 0 then
          begin
            FLastError := 'malformed MP4 box size';
            Close;
            Exit;
          end;
        if typ = 'moov' then
          begin
            if not StreamReadBytes(AStream, payloadSize, moov) then
              begin
                FLastError := 'failed to read MP4 moov box';
                Close;
                Exit;
              end;
            Break;
          end;
        Inc(pos, hdrLen + payloadSize);
      end;
    if Length(moov) = 0 then
      begin
        FLastError := 'MP4 has no moov box';
        Close;
        Exit;
      end;
    if not ParseMoov(moov, 0, Length(moov)) then
      begin
        Close;
        Exit;
      end;
    if Length(FTracks) = 0 then
      begin
        FLastError := 'MP4 has no tracks';
        Close;
        Exit;
      end;
    FOpened := True;
    Result := True;
  except
    on E: Core_Exception do
      begin
        FLastError := 'MP4 open error: ' + E.Message;
        Close;
        Result := False;
      end;
  end;
end;

function TMP4Reader.ParseMoov(const AData: TBytes; AStart, AEnd: Integer): Boolean;
var
  p, payloadStart, boxEnd: Integer;
  typ: string;
begin
  Result := False;
  p := AStart;
  while p + 8 <= AEnd do
    begin
      if not ReadBoxHeaderAt(AData, p, AEnd, typ, payloadStart, boxEnd) then
        Exit;
      if typ = 'trak' then
        begin
          if not ParseTrak(AData, payloadStart, boxEnd) then
            Exit;
        end;
      p := boxEnd;
    end;
  Result := Length(FTracks) > 0;
end;

function TMP4Reader.ParseTrak(const AData: TBytes; AStart, AEnd: Integer): Boolean;
var
  p, payloadStart, boxEnd, q, childStart, childEnd: Integer;
  minfPos, minfEnd, innerStart, innerEnd: Integer;
  innerTyp, typ, subTyp: string;
  trackID, width, height, timescale, sampleRate, channels, bitrate: Integer;
  duration, wfix, hfix: Int64;
  handler: string;
  version: Integer;
  codec: TCodecKind;
  codecClass: TContainerCodecClass;
  codecPrivate: TBytes;
  sttsCounts, sttsDeltas, sampleSizes, chunkOffsets, stscFirst, stscSPC, cttsCounts, cttsOffsets: array of Int64;
  stssList: array of Int64;
  keyFlags: array of Boolean;
  sampleSizeConst: Int64;
  sampleCount, i, j, k, chunkCount, sampleIdx, curChunk: Integer;
  spc, stscIdx: Integer;
  off: Int64;
  track: TReadTrack;
  hasStss, hasCtts, useCo64: Boolean;

  function FourAt(AOffset: Integer): string;
  var
    x: Integer;
  begin
    Result := '';
    for x := 0 to 3 do
      if AOffset + x < Length(AData) then
        Result := Result + Chr(AData[AOffset + x]);
  end;

  procedure ParseSampleEntry(AEntryStart, AEntryEnd: Integer);
  var
    ep, eps, epe: Integer;
    et: string;
    childP, childS, childE: Integer;
    ctyp: string;
    widthV, heightV, chV: Integer;
    srV: Integer;
    tmpPriv: TBytes;
    oti: Integer;
    esdsData: TBytes;
    ep2: Integer;
    tag, descLen: Integer;
    b: Byte;
  begin
    if not ReadBoxHeaderAt(AData, AEntryStart, AEntryEnd, et, eps, epe) then
      Exit;
    codecPrivate := nil;
    oti := 0;
    codec := ckUnknown;
    codecClass := FindCodecByMp4Entry(et);
    if codecClass <> nil then
      codec := codecClass.Kind;
    if (codecClass <> nil) and (codecClass.TrackKind = tkVideo) then
      begin
        widthV := ReadU16BE(AData, eps + 24);
        heightV := ReadU16BE(AData, eps + 26);
        width := widthV;
        height := heightV;
        childP := eps + 78;
      end
    else
      begin
        channels := ReadU16BE(AData, eps + 16);
        sampleRate := ReadU32BE(AData, eps + 24) shr 16;
        chV := channels;
        srV := sampleRate;
        childP := eps + 28;
        if chV <= 0 then channels := 1;
        if srV <= 0 then sampleRate := 44100;
      end;
    while childP + 8 <= epe do
      begin
        if not ReadBoxHeaderAt(AData, childP, epe, ctyp, childS, childE) then
          Break;
        if (codecClass <> nil) and (codecClass.ConfigBoxFourCC <> '') and
          SameText(ctyp, codecClass.ConfigBoxFourCC) then
          begin
            tmpPriv := BytesCopy(AData, childS, childE - childS);
            if codecClass.DecodeMp4ConfigBox(ctyp, tmpPriv, codecPrivate) then
              ;
          end
        else if ctyp = 'esds' then
          begin
            esdsData := BytesCopy(AData, childS, childE - childS);
            { Walk the ES_Descriptor -> DecoderConfigDescriptor tree. }
            ep2 := 4; { version/flags }
            while ep2 < Length(esdsData) do
              begin
                tag := esdsData[ep2];
                Inc(ep2);
                descLen := 0;
                while ep2 < Length(esdsData) do
                  begin
                    b := esdsData[ep2];
                    Inc(ep2);
                    descLen := (descLen shl 7) or (b and $7F);
                    if (b and $80) = 0 then
                      Break;
                  end;
                if tag = 3 then
                  begin
                    { ES_ID(2) + flags(1), then DecoderConfigDescriptor follows }
                    Inc(ep2, 3);
                    Continue;
                  end;
                if tag = 4 then
                  begin
                    if ep2 < Length(esdsData) then
                      oti := esdsData[ep2]
                    else
                      oti := 0;
                    if (oti = $6B) or (oti = $69) then
                      begin
                        codec := ckMP3;
                        codecClass := TMP3AudioCodec;
                        codecPrivate := nil;
                      end
                    else if oti = $40 then
                      begin
                        codec := ckAAC;
                        codecClass := TAACAudioCodec;
                      end;
                    if ep2 + 9 <= Length(esdsData) then
                      bitrate := Integer(ReadU32BE(esdsData, ep2 + 5)) div 1000;
                    { fixed DecoderConfigDescriptor fields: 13 bytes; nested
                      DecoderSpecificInfo (tag 5) follows inside this payload. }
                    Inc(ep2, 13);
                    Continue;
                  end;
                if tag = 5 then
                  begin
                    if codec = ckAAC then
                      codecPrivate := BytesCopy(esdsData, ep2, descLen);
                    Inc(ep2, descLen);
                    Continue;
                  end;
                if descLen > 0 then
                  Inc(ep2, descLen);
              end;
          end;
        childP := childE;
      end;
  end;

  procedure ParseStbl(ASt, AEn: Integer);
  var
    bp, bps, be: Integer;
    bt: string;
    ep, ec, l: Integer;
  begin
    bp := ASt;
    while bp + 8 <= AEn do
      begin
        if not ReadBoxHeaderAt(AData, bp, AEn, bt, bps, be) then
          Break;
        if bt = 'stsd' then
          begin
            ep := bps + 8;
            ParseSampleEntry(ep, be);
          end
        else if bt = 'stts' then
          begin
            ec := ReadU32BE(AData, bps + 4);
            SetLength(sttsCounts, ec);
            SetLength(sttsDeltas, ec);
            for ep := 0 to ec - 1 do
              begin
                sttsCounts[ep] := ReadU32BE(AData, bps + 8 + ep * 8);
                sttsDeltas[ep] := ReadU32BE(AData, bps + 12 + ep * 8);
              end;
          end
        else if bt = 'stsc' then
          begin
            ec := ReadU32BE(AData, bps + 4);
            SetLength(stscFirst, ec);
            SetLength(stscSPC, ec);
            for ep := 0 to ec - 1 do
              begin
                stscFirst[ep] := ReadU32BE(AData, bps + 8 + ep * 12);
                stscSPC[ep] := ReadU32BE(AData, bps + 12 + ep * 12);
              end;
          end
        else if bt = 'stsz' then
          begin
            sampleSizeConst := ReadU32BE(AData, bps + 4);
            sampleCount := ReadU32BE(AData, bps + 8);
            SetLength(sampleSizes, sampleCount);
            if sampleSizeConst = 0 then
              for ep := 0 to sampleCount - 1 do
                sampleSizes[ep] := ReadU32BE(AData, bps + 12 + ep * 4)
            else
              for ep := 0 to sampleCount - 1 do
                sampleSizes[ep] := sampleSizeConst;
          end
        else if (bt = 'stco') or (bt = 'co64') then
          begin
            ec := ReadU32BE(AData, bps + 4);
            useCo64 := bt = 'co64';
            SetLength(chunkOffsets, ec);
            for ep := 0 to ec - 1 do
              if useCo64 then
                chunkOffsets[ep] := Int64(ReadU64BE(AData, bps + 8 + ep * 8))
              else
                chunkOffsets[ep] := ReadU32BE(AData, bps + 8 + ep * 4);
          end
        else if bt = 'stss' then
          begin
            ec := ReadU32BE(AData, bps + 4);
            hasStss := True;
            { Sample count is not known until stsz has been parsed, so collect
              the 1-based sync sample numbers and expand them after stsz. }
            SetLength(stssList, ec);
            for ep := 0 to ec - 1 do
              stssList[ep] := ReadU32BE(AData, bps + 8 + ep * 4);
          end
        else if bt = 'ctts' then
          begin
            ec := ReadU32BE(AData, bps + 4);
            hasCtts := True;
            SetLength(cttsCounts, ec);
            SetLength(cttsOffsets, ec);
            for ep := 0 to ec - 1 do
              begin
                cttsCounts[ep] := ReadU32BE(AData, bps + 8 + ep * 8);
                if AData[bps] = 1 then
                  cttsOffsets[ep] := ReadI32BE(AData, bps + 12 + ep * 8)
                else
                  cttsOffsets[ep] := ReadU32BE(AData, bps + 12 + ep * 8);
              end;
          end;
        bp := be;
      end;
  end;

begin
  Result := False;
  FillChar(track, SizeOf(track), 0);
  trackID := 0;
  width := 0;
  height := 0;
  timescale := 0;
  duration := 0;
  handler := '';
  codec := ckUnknown;
  codecPrivate := nil;
  sampleRate := 0;
  channels := 0;
  bitrate := 0;
  sampleCount := 0;
  sampleSizeConst := 0;
  hasStss := False;
  hasCtts := False;
  useCo64 := False;
  chunkCount := 0;
  p := AStart;
  while p + 8 <= AEnd do
    begin
      if not ReadBoxHeaderAt(AData, p, AEnd, typ, payloadStart, boxEnd) then
        Exit;
      if typ = 'tkhd' then
        begin
          version := AData[payloadStart];
          if version = 1 then
            begin
              trackID := ReadU32BE(AData, payloadStart + 20);
              wfix := ReadU32BE(AData, boxEnd - 8);
              hfix := ReadU32BE(AData, boxEnd - 4);
            end
          else
            begin
              trackID := ReadU32BE(AData, payloadStart + 12);
              wfix := ReadU32BE(AData, boxEnd - 8);
              hfix := ReadU32BE(AData, boxEnd - 4);
            end;
          width := Integer(wfix shr 16);
          height := Integer(hfix shr 16);
        end
      else if typ = 'mdia' then
        begin
          q := payloadStart;
          while q + 8 <= boxEnd do
            begin
              if not ReadBoxHeaderAt(AData, q, boxEnd, typ, childStart, childEnd) then
                Break;
              if typ = 'mdhd' then
                begin
                  version := AData[childStart];
                  if version = 1 then
                    begin
                      timescale := ReadU32BE(AData, childStart + 20);
                      duration := ReadU64BE(AData, childStart + 24);
                    end
                  else
                    begin
                      timescale := ReadU32BE(AData, childStart + 12);
                      duration := ReadU32BE(AData, childStart + 16);
                    end;
                end
              else if typ = 'hdlr' then
                handler := FourAt(childStart + 8)
              else if typ = 'minf' then
                begin
                  minfPos := childStart;
                  minfEnd := childEnd;
                  while minfPos + 8 <= minfEnd do
                    begin
                      if not ReadBoxHeaderAt(AData, minfPos, minfEnd, innerTyp,
                        innerStart, innerEnd) then
                        Break;
                      if innerTyp = 'stbl' then
                        ParseStbl(innerStart, innerEnd);
                      minfPos := innerEnd;
                    end;
                end;
              q := childEnd;
            end;
        end;
      p := boxEnd;
    end;

  if trackID <= 0 then
    Exit;

  { Build sample table from chunks/offsets/sizes. }
  sampleCount := Length(sampleSizes);
  SetLength(track.Samples, sampleCount);
  if hasStss then
    begin
      SetLength(keyFlags, sampleCount);
      for i := 0 to sampleCount - 1 do
        keyFlags[i] := False;
      for i := 0 to Length(stssList) - 1 do
        if (stssList[i] >= 1) and (stssList[i] <= sampleCount) then
          keyFlags[stssList[i] - 1] := True;
    end;
  if sampleCount > 0 then
    begin
      if Length(sttsCounts) = 0 then
        Exit;
      if Length(stscFirst) = 0 then
        Exit;
      if Length(chunkOffsets) = 0 then
        Exit;
      { assign offsets by walking chunks }
      sampleIdx := 0;
      stscIdx := 0;
      for curChunk := 1 to Length(chunkOffsets) do
        begin
          while (stscIdx + 1 < Length(stscFirst)) and
            (stscFirst[stscIdx + 1] <= curChunk) do
            Inc(stscIdx);
          spc := Integer(stscSPC[stscIdx]);
          off := chunkOffsets[curChunk - 1];
          for k := 0 to spc - 1 do
            begin
              if sampleIdx >= sampleCount then
                Break;
              track.Samples[sampleIdx].Offset := off;
              track.Samples[sampleIdx].Size := sampleSizes[sampleIdx];
              Inc(off, sampleSizes[sampleIdx]);
              Inc(sampleIdx);
            end;
        end;
      if sampleIdx <> sampleCount then
        begin
          FLastError := 'MP4 sample table is inconsistent (stsc/stco/stsz)';
          Exit;
        end;
      { durations and DTS from stts }
      sampleIdx := 0;
      off := 0; { running DTS }
      for i := 0 to Length(sttsCounts) - 1 do
        for j := 0 to sttsCounts[i] - 1 do
          begin
            if sampleIdx >= sampleCount then
              Break;
            track.Samples[sampleIdx].DTS := off;
            track.Samples[sampleIdx].PTS := off;
            track.Samples[sampleIdx].Duration := sttsDeltas[i];
            off := off + sttsDeltas[i];
            Inc(sampleIdx);
          end;
      if sampleIdx <> sampleCount then
        begin
          FLastError := 'MP4 stts does not match sample count';
          Exit;
        end;
      { ctts offsets }
      if hasCtts then
        begin
          sampleIdx := 0;
          for i := 0 to Length(cttsCounts) - 1 do
            for j := 0 to cttsCounts[i] - 1 do
              begin
                if sampleIdx >= sampleCount then
                  Break;
                track.Samples[sampleIdx].PTS := track.Samples[sampleIdx].DTS + cttsOffsets[i];
                Inc(sampleIdx);
              end;
        end;
      { sync flags: stss lists sync samples; absence means all samples sync }
      if hasStss then
        begin
          for i := 0 to sampleCount - 1 do
            track.Samples[i].IsKey := keyFlags[i];
        end
      else
        for i := 0 to sampleCount - 1 do
          track.Samples[i].IsKey := True;
    end;

  track.Info.Index := Length(FTracks);
  track.Info.TrackID := trackID;
  if handler = 'vide' then
    track.Info.Kind := tkVideo
  else
    track.Info.Kind := tkAudio;
  track.Info.Codec := codec;
  track.Info.CodecName := CodecKindName(codec);
  track.Info.Width := width;
  track.Info.Height := height;
  if (sampleRate <= 0) and (handler <> 'vide') and (timescale > 0) then
    sampleRate := Integer(timescale);
  track.Info.SampleRate := sampleRate;
  track.Info.Channels := channels;
  track.Info.Bitrate := bitrate;
  track.Info.Timescale := timescale;
  track.Info.Duration := duration;
  track.Info.SampleCount := Length(track.Samples);
  track.Info.KeyFrameCount := 0;
  for i := 0 to Length(track.Samples) - 1 do
    if track.Samples[i].IsKey then
      Inc(track.Info.KeyFrameCount);
  track.Info.CodecPrivate := codecPrivate;
  track.Info.Language := 'und';

  SetLength(FTracks, Length(FTracks) + 1);
  FTracks[Length(FTracks) - 1] := track;
  Result := True;
end;

end.
