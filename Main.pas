unit Main;

interface

uses
  Winapi.Windows, Winapi.Messages, System.SysUtils, System.Variants, System.Classes, Vcl.Graphics,
  Vcl.Controls, Vcl.Forms, Vcl.Dialogs, IdBaseComponent, IdComponent,
  IdTCPConnection, IdTCPClient, IdUDPClient, IdGlobal, IdHTTP, Vcl.Grids, Vcl.StdCtrls, Vcl.ExtCtrls,
  Clipbrd, System.NetEncoding,
  System.Net.URLClient, System.Net.HttpClient, System.Net.HttpClientComponent,
  Vcl.ComCtrls, System.ImageList, Vcl.ImgList, Vcl.Menus,
  System.Generics.Collections, System.IOUtils, Winapi.ShellAPI, System.IniFiles,
  System.Win.Registry, System.JSON, Vcl.Imaging.pngimage, Vcl.Themes, System.DateUtils, System.UITypes, System.Types, Vcl.CheckLst;

type
  TForm1 = class; // Предварительное объявление

  // Поток проверки TCP-соединения с привязкой к строке StringGrid
  TTCPCheckThread = class(TThread)
  private
    FForm: TForm1;
    FRowIndex: Integer;
    FIP: string;
    FPort: Integer;
    FUdp: Boolean; // True — сервер OpenVPN по UDP, проверяем UDP-пакетом, а не TCP-коннектом
    FStatus: string;
    procedure UpdateUI;
  protected
    procedure Execute; override;
  public
    constructor Create(AForm: TForm1; ARowIndex: Integer; AIP: string; APort: Integer; AUdp: Boolean = False);
  end;

  // Фоновый поток для скачивания и парсинга серверов
  TUpdateThread = class(TThread)
  private
    FForm: TForm1;
    FErrorMessage: string;
    FSuccess: Boolean;
    FIsAuto: Boolean; // True — запущено таймером автообновления, а не нажатием «Обновить»
    FTempServers: TStringList;
    FTempOvpn: TDictionary<string, string>;
    FTempHostNames: TDictionary<string, string>; // IP -> полное имя хоста (xxx.opengw.net), нужно для SSTP
    FTempProtocols: TDictionary<string, Integer>; // IP -> флаги ProtoSoftEther/ProtoSstp со страницы vpngate.net
    FProtocolsLoaded: Boolean; // страницу удалось загрузить и разобрать — иначе прежние данные не трогаем
    FPageServers: TStringList; // серверы со страницы vpngate.net (с SoftEther по TCP) — добавляются те, которых нет в API
    FPageHostNames: TDictionary<string, string>;
    procedure UpdateUI;
  protected
    procedure Execute; override;
  public
    constructor Create(AForm: TForm1; AIsAuto: Boolean = False);
    destructor Destroy; override;
  end;

  TSoftEtherAction = (seaConnect, seaDisconnect);

  // Поток, который настраивает и подключает/отключает соединение SoftEther
  // через утилиту vpncmd.exe (управляет уже установленным SoftEther VPN
  // Client), не блокируя интерфейс — каждый вызов vpncmd — это отдельный
  // внешний процесс, который может занять секунду и больше.
  TSoftEtherThread = class(TThread)
  private
    FForm: TForm1;
    FAction: TSoftEtherAction;
    FServerIP: string;
    FServerPort: Integer;
    FStatusText: string;
    FConnectedIP: string; // IP сервера, который нужно (пере)отметить подключённым в таблице ('' — снять отметку)
    FFailReason: string;  // коротко, почему попытка не удалась — для сводки каскада перебора
    FFatal: Boolean;      // ошибка не из-за сервера (SoftEther не принял настройки и т.п.) — перебор продолжать бессмысленно
    FAttemptId: Integer;  // номер этой попытки (см. TForm1.FSoftEtherAttemptId)
    procedure DisconnectOtherAccounts;
    function Superseded: Boolean;
    function RunCmd(const Args: string; out Output: string; LogOutput: Boolean = True): DWORD;
    procedure SyncStatus;
    procedure SyncConnectedIP;
    procedure SyncConnectFailed;
  protected
    procedure Execute; override;
  public
    constructor Create(AForm: TForm1; AAction: TSoftEtherAction; const AServerIP: string; AServerPort: Integer);
  end;

  // Один замер пинга для графика в верхней панели (см. TForm1.PingGraphTimerTick):
  // обычный ping.exe в фоне, чтобы интерфейс не подвисал на таймауте
  TGraphPingThread = class(TThread)
  private
    FForm: TForm1;
    FTarget: string;
    FPingText: string;
    procedure SyncResult;
  protected
    procedure Execute; override;
  public
    constructor Create(AForm: TForm1; const ATarget: string);
  end;

  TSstpAction = (ssaConnect, ssaDisconnect);

  // Подключение через встроенный VPN-клиент Windows по протоколу MS-SSTP
  // (без SoftEther). SSTP — это VPN внутри обычного HTTPS, поэтому он часто
  // проходит там, где провайдер распознаёт и режет OpenVPN и протокол
  // SoftEther. Подключение Windows создаётся через PowerShell
  // (Add-VpnConnection) и поднимается/опускается через rasdial.exe —
  // ни то ни другое не требует прав администратора.
  TSstpThread = class(TThread)
  private
    FForm: TForm1;
    FAction: TSstpAction;
    FServerIP: string;
    FServerAddress: string; // имя хоста[:порт] для Windows
    FStatusText: string;
    FConnectedIP: string;
    FInProgress: Boolean; // True — подключение ещё устанавливается (SSTP остаётся «используемым», хотя IP пока пуст)
    FAttemptId: Integer;
    function Superseded: Boolean;
    procedure SyncStatus;
    procedure SyncConnected;
  protected
    procedure Execute; override;
  public
    constructor Create(AForm: TForm1; AAction: TSstpAction; const AServerIP, AServerAddress: string);
  end;

  // Фоновая проверка активного SoftEther-подключения: спрашивает у vpncmd,
  // жива ли сессия (то же самое, что уже используется при установлении
  // соединения), и параллельно пингует сам сервер — только для отображения.
  // FGeneration — "поколение" подключения (см. TForm1.FConnectionGeneration):
  // если пользователь успел отключиться/переподключиться, пока эта проверка
  // выполнялась, её результат уже устарел и должен быть просто отброшен.
  TConnectionMonitorThread = class(TThread)
  private
    FForm: TForm1;
    FTargetIP: string;
    FGeneration: Integer;
    FViaSstp: Boolean; // подключение через SSTP Windows — проверяем его через rasdial, а не vpncmd
    FSessionAlive: Boolean;
    FPingText: string;
    procedure SyncResult;
  protected
    procedure Execute; override;
  public
    constructor Create(AForm: TForm1; const ATargetIP: string; AGeneration: Integer; AViaSstp: Boolean = False);
  end;

  // Проверяет последний релиз на GitHub (см. GitHubRepoOwner/GitHubRepoName)
  // и сравнивает его тег версии с AppVersion. Ничего не скачивает и не
  // подменяет сам исполняемый файл — только показывает ссылку на страницу
  // релиза, если версия там новее (самозамена запущенного .exe — отдельная,
  // куда более рискованная задача, тут сознательно не реализована).
  TAppUpdateCheckThread = class(TThread)
  private
    FForm: TForm1;
    FSilent: Boolean; // True — тихая проверка при запуске: ничего не сообщаем, если обновлений нет или сеть недоступна
    FSuccess: Boolean;
    FLatestVersion: string;
    FReleaseUrl: string;
    procedure SyncResult;
  protected
    procedure Execute; override;
  public
    constructor Create(AForm: TForm1; ASilent: Boolean);
  end;

  // Скачивает готовое PNG-изображение QR-кода с внешнего сервиса
  // api.qrserver.com (никакой QR-кодировщик в саму программу не встраиваем —
  // это отдельный, довольно объёмный алгоритм, а тут кодируется всего
  // IP:Порт, пара десятков байт). QR специально не содержит сам .ovpn —
  // см. комментарий у TForm1.ShowServerQRCode.
  TQRCodeFetchThread = class(TThread)
  private
    FForm: TForm1;
    FQRText: string;
    FSuccess: Boolean;
    FImageBytes: TBytes;
    procedure SyncResult;
  protected
    procedure Execute; override;
  public
    constructor Create(AForm: TForm1; const AQRText: string);
  end;

  TForm1 = class(TForm)
    Panel1: TPanel;
    Button1: TButton;
    Button2: TButton;
    Button3: TButton;
    ButtonInfo: TButton;
    StringGrid1: TStringGrid;
    NetHTTPClient1: TNetHTTPClient;
    ProgressBar1: TProgressBar;
    ImageList1: TImageList;
    StatusBar1: TStatusBar;
    PopupMenu1: TPopupMenu;
    MenuCopyIP: TMenuItem;
    MenuCopyPort: TMenuItem;
    MenuRecheckServer: TMenuItem;
    MenuSaveOvpn: TMenuItem;
    MenuConnectSoftEther: TMenuItem;
    MenuConnectSstp: TMenuItem;
    MenuDisconnectSoftEther: TMenuItem;
    SaveDialog1: TSaveDialog;
    OpenDialog1: TOpenDialog;
    TrayIcon1: TTrayIcon;
    TrayPopupMenu: TPopupMenu;
    MenuTrayShow: TMenuItem;
    MenuTrayExit: TMenuItem;
    ButtonSettings: TButton;
    UpdateTimer: TTimer;
    LblCountry: TLabel;
    ComboCountry: TComboBox;
    ChkFavoritesOnly: TCheckBox;
    MenuToggleFavorite: TMenuItem;
    MenuShowQR: TMenuItem;
    PingTimer: TTimer;
    MenuTrayQuickConnect: TMenuItem;
    MenuTrayCheckUpdate: TMenuItem;
    procedure Button1Click(Sender: TObject);
    procedure Button2Click(Sender: TObject);
    procedure Button3Click(Sender: TObject);
    procedure ButtonInfoClick(Sender: TObject);
    procedure FormCreate(Sender: TObject);
    procedure FormDestroy(Sender: TObject);
    procedure NetHTTPClient1ValidateServerCertificate(const Sender: TObject;
      const ARequest: TURLRequest; const Certificate: TCertificate;
      var Accepted: Boolean);
    procedure StringGrid1DrawCell(Sender: TObject; ACol, ARow: Integer;
      Rect: TRect; State: TGridDrawState);
    procedure FormResize(Sender: TObject);
    procedure StringGrid1MouseDown(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Integer);
    procedure StringGrid1DblClick(Sender: TObject);
    procedure MenuCopyIPClick(Sender: TObject);
    procedure MenuCopyPortClick(Sender: TObject);
    procedure MenuRecheckServerClick(Sender: TObject);
    procedure MenuSaveOvpnClick(Sender: TObject);
    procedure MenuConnectSoftEtherClick(Sender: TObject);
    procedure MenuConnectSstpClick(Sender: TObject);
    procedure MenuDisconnectSoftEtherClick(Sender: TObject);
    procedure TrayIcon1DblClick(Sender: TObject);
    procedure MenuTrayShowClick(Sender: TObject);
    procedure MenuTrayExitClick(Sender: TObject);
    procedure ButtonSettingsClick(Sender: TObject);
    procedure UpdateTimerTimer(Sender: TObject);
    procedure ComboCountryChange(Sender: TObject);
    procedure ChkFavoritesOnlyClick(Sender: TObject);
    procedure MenuToggleFavoriteClick(Sender: TObject);
    procedure MenuShowQRClick(Sender: TObject);
    procedure PingTimerTimer(Sender: TObject);
    procedure MenuTrayQuickConnectClick(Sender: TObject);
    procedure MenuTrayCheckUpdateClick(Sender: TObject);
  private
    FOvpnConfigs: TDictionary<string, string>; // IP -> декодированный .ovpn (заполняется при обновлении списка)
    FHostNames: TDictionary<string, string>;   // IP -> имя хоста xxx.opengw.net (для SSTP; хранится в hostnames.txt)
    FServerProtocols: TDictionary<string, Integer>; // IP -> какие протоколы поддерживает сервер (ProtoSoftEther/ProtoSstp; нет записи — неизвестно)
    FSstpInUse: Boolean;                        // True — текущее (или устанавливаемое) подключение идёт через SSTP Windows, а не SoftEther
    FSstpAttemptId: Integer;                    // Номер последнего запущенного TSstpThread (как FSoftEtherAttemptId)
    FPingGraph: TPaintBox;                      // График пинга в верхней панели (создаётся в FormCreate)
    FPingHistory: TList<Integer>;               // Последние замеры пинга, мс (старые в начале; -1 — ответа не было)
    FPingGraphIP: string;                       // К какому адресу относится FPingHistory
    FPingGraphTimer: TTimer;                    // Замеры для графика — постоянно, с VPN и без
    FPingGraphBusy: Boolean;                    // Предыдущий замер ещё идёт — следующий тик пропускаем
    FPingGraphHost: string;                     // Что пинговать, пока VPN не подключён (настройка)
    FPingGraphSeconds: Integer;                 // Интервал замеров для графика, секунд (настройка)
    FKeepServersHours: Integer;                 // Сколько часов хранить серверы, пропавшие из выдачи VPN Gate (0 — не хранить; настройка)
    FSkipCountries: TStringList;                // Страны, которые «Быстрое подключение» и автопереподключение пропускают (настройка)
    FQuickButton: TButton;                      // «Быстрое подключение» / «Остановить перебор» / «Отключить VPN» в верхней панели
    FCheckQueue: TStringList;                   // Очередь проверок доступности: "IP|порт|U" (U — UDP); см. PumpCheckQueue
    FRunningChecks: Integer;                    // Сколько проверок идёт сейчас
    FCheckTotal, FCheckDone, FCheckWorking: Integer; // Прогресс текущей серии проверок (для полосы прогресса)
    LblProgress: TLabel;                        // Подпись рядом с ProgressBar1: что сейчас происходит
    FContextRow: Integer;                      // Строка, по которой кликнули правой кнопкой (для контекстного меню)
    FSortColumn: Integer;                      // Текущая колонка сортировки (-1 — нет)
    FSortAscending: Boolean;                   // Направление текущей сортировки
    FVpnCmdPath: string;                       // Путь к vpncmd.exe (SoftEther VPN Client), находится один раз
    FConnectedServerIP: string;                // IP сервера, к которому сейчас поднято SoftEther-подключение ('' — нет)
    FMasterList: TStringList;                  // Полный список серверов — единственный источник истины; таблица всегда перестраивается из него (см. RebuildGridFromMaster)
    FShowingWorkingOnly: Boolean;               // True — в таблице показаны только серверы со статусом «Работает!»
    FFilterCountry: string;                     // '' — все страны, иначе точное совпадение с колонкой «Страна»
    FFavoritesOnly: Boolean;                    // True — в таблице показаны только избранные серверы
    FFavorites: TStringList;                    // Множество IP избранных серверов (Sorted, без дублей)
    FRemovedServers: TStringList;               // IP серверов, удалённых пользователем: больше не показываются, даже если снова придут в выдаче (removed_servers.txt)
    MenuRemoveServer: TMenuItem;                // «Удалить сервер» в контекстном меню (создаётся в FormCreate)
    FAutoUpdateEnabled: Boolean;                // Включено ли автообновление списка серверов по таймеру
    FAutoUpdateMinutes: Integer;                // Интервал автообновления, в минутах
    FAutoReconnectEnabled: Boolean;             // Переподключаться ли автоматически к другому серверу при обрыве связи
    FConnectionGeneration: Integer;             // Увеличивается при каждом (пере)подключении/отключении — отсекает устаревшие результаты фоновых проверок
    FSoftEtherAttemptId: Integer;               // Номер последнего запущенного TSoftEtherThread — более старые потоки по нему понимают, что их попытка уже отменена
    FConsecutiveDrops: Integer;                 // Сколько подряд проверок связи подряд не прошли
    FReconnecting: Boolean;                     // True между обнаружением обрыва и стартом нового TSoftEtherThread — не даёт запустить переподключение дважды подряд
    FCascadeAttemptIPs: TStringList;            // IP серверов, уже испробованных в текущем каскаде подключения (nil — каскад не идёт)
    FCascadeRemaining: Integer;                 // Сколько ещё серверов можно попробовать в текущем каскаде
    FCascadeResults: TStringList;               // «IP — причина» для каждого сервера, не подключившегося в текущем каскаде
    procedure StartServerListUpdate(AIsAuto: Boolean);
    procedure LoadAutoUpdateSettings;
    procedure SaveAutoUpdateSettings;
    procedure ApplyAutoUpdateTimer;
    procedure ShowAutoUpdateSettingsDialog;
    procedure SaveListToFile;
    procedure UpdateStats;
    procedure UpdateSortHeaders;
    procedure SaveOvpnForRow(ARow: Integer);
    function LocateVpnCmd: string;
    procedure StartCheckForRow(ARow: Integer);
    procedure PumpCheckQueue;
    procedure UpdateQuickButton;
    procedure QuickButtonClick(Sender: TObject);
    procedure CheckFinished(Working: Boolean);
    procedure UpdateCheckProgress;
    procedure StopChecks;
    procedure MergeFreshServers(Fresh: TStrings);
    procedure LoadHostNames;
    procedure SaveHostNames;
    procedure LoadServerProtocols;
    procedure SaveServerProtocols;
    function ServerLacksProtocol(const IP: string; Proto: Integer): Boolean;
    procedure SetVpnStatusText(const S: string; const Details: string = '');
    procedure SetConnectedServerIP(const IP: string);
    function EnsureElevatedForSoftEther: Boolean;
    procedure ApplicationMinimize(Sender: TObject);
    procedure RestoreFromTray;
    procedure RebuildGridFromMaster;
    procedure ApplySort;
    procedure UpdateMasterStatus(const IP, NewStatus: string);
    procedure PopulateCountryCombo;
    procedure LoadFavorites;
    procedure SaveFavorites;
    function IsFavorite(const IP: string): Boolean;
    function IsRemovedServer(const IP: string): Boolean;
    procedure SaveRemovedServers;
    procedure MenuRemoveServerClick(Sender: TObject);
    procedure RestoreRemovedServersClick(Sender: TObject);
    procedure ToggleFavorite(const IP: string);
    function FindBestServerRow(out IP: string; out Port: Integer; const ExcludeIP: string = '';
      ExcludeIPs: TStrings = nil): Boolean;
    procedure ConnectToServer(const IP: string; APort: Integer);
    procedure ReconnectToNextBestServer(const ExcludeIP: string);
    procedure HandleMonitorResult(SessionAlive: Boolean; const PingText: string);
    procedure AddPingSample(const PingText: string);
    procedure PingGraphTimerTick(Sender: TObject);
    procedure HandleGraphPing(const Target, PingText: string);
    procedure ApplyPingGraphTimer;
    procedure PingGraphPaint(Sender: TObject);
    procedure StartCascadeConnect(const InitialExcludeIP: string);
    procedure TryNextCascadeCandidate;
    procedure HandleConnectAttemptFailed(const FailedIP, Reason: string; Fatal: Boolean = False);
    function IsCascadeCandidate(const Cols: TArray<string>; const ExcludeIP: string; ExcludeIPs: TStrings): Boolean;
    function CountCascadeCandidates(ExcludeIPs: TStrings): Integer;
    procedure FinishCascadeWithFailure(const Headline: string);
    procedure ShowServerQRCode(const QRText: string; const ImageBytes: TBytes; Success: Boolean);
  public
    { Public declarations }
  end;

var
  Form1: TForm1;

implementation

{$R *.dfm}

const
  // Базовые (без стрелки сортировки) подписи сортируемых колонок:
  // 1 - IP, 2 - Порт, 3 - Страна, 4 - Пинг (мс), 5 - Скорость (Мбит/с)
  ColHeaderBase: array[1..5] of string = ('IP', 'Порт', 'Страна', 'Пинг, мс', 'Скорость, Мбит/с');

  // Версия программы — при выпуске новой сборки менять вручную здесь и
  // одновременно создавать на GitHub релиз с тегом вида "v1.2.0" (см.
  // TAppUpdateCheckThread): у выложенного .exe и у тега должна быть одна
  // и та же версия, иначе проверка обновлений будет врать.
  AppVersion = '1.3.0';
  GitHubRepoOwner = 'babamurad';
  GitHubRepoName = 'MyVPNGate';

// Сравнение IP-адресов по числовым октетам, а не как обычных строк
// (иначе, например, "10.0.0.1" оказался бы "меньше" "9.0.0.1")
function CompareIP(const A, B: string): Integer;
var
  PartsA, PartsB: TArray<string>;
  i, VA, VB: Integer;
begin
  PartsA := A.Split(['.']);
  PartsB := B.Split(['.']);
  Result := 0;
  for i := 0 to 3 do
  begin
    if i < Length(PartsA) then VA := StrToIntDef(PartsA[i], 0) else VA := 0;
    if i < Length(PartsB) then VB := StrToIntDef(PartsB[i], 0) else VB := 0;
    if VA <> VB then
    begin
      Result := VA - VB;
      Exit;
    end;
  end;
end;

// Сравнение версий вида "1.2.0" (тег релиза GitHub может начинаться с "v" —
// её отбрасываем). Результат > 0, если A новее B; < 0 — если A старее.
function CompareVersions(const A, B: string): Integer;
var
  CleanA, CleanB: string;
  PartsA, PartsB: TArray<string>;
  i, VA, VB, PartCount: Integer;
begin
  CleanA := A;
  if (CleanA <> '') and CharInSet(CleanA[1], ['v', 'V']) then
    Delete(CleanA, 1, 1);
  CleanB := B;
  if (CleanB <> '') and CharInSet(CleanB[1], ['v', 'V']) then
    Delete(CleanB, 1, 1);

  PartsA := CleanA.Split(['.']);
  PartsB := CleanB.Split(['.']);
  Result := 0;

  PartCount := Length(PartsA);
  if Length(PartsB) > PartCount then PartCount := Length(PartsB);

  for i := 0 to PartCount - 1 do
  begin
    if i < Length(PartsA) then VA := StrToIntDef(PartsA[i], 0) else VA := 0;
    if i < Length(PartsB) then VB := StrToIntDef(PartsB[i], 0) else VB := 0;
    if VA <> VB then
    begin
      Result := VA - VB;
      Exit;
    end;
  end;
end;

// Консольные утилиты Windows (ping, rasdial) пишут в OEM-кодировке (cp866 у
// русской Windows), а RunProcessCapture читает вывод как ANSI (cp1251) —
// русский текст превращался в кракозябры. Возвращаем исходные байты и
// декодируем их правильно.
function OemToString(const AnsiDecoded: string): string;
var
  Oem: TEncoding;
begin
  Result := AnsiDecoded;
  try
    Oem := TEncoding.GetEncoding(GetOEMCP);
    try
      Result := Oem.GetString(TEncoding.ANSI.GetBytes(AnsiDecoded));
    finally
      Oem.Free;
    end;
  except
  end;
end;

// Достаёт число миллисекунд из вывода ping.exe — только для отображения
// (само определение "жив/не жив" опирается на код завершения ping.exe, а не
// на разбор текста). Понимает и английскую ("time=23ms"/"time<1ms"), и
// русскую ("время=23мс"/"время<1мс") локаль Windows; если формат не узнан —
// просто возвращает '-', не мешая остальной логике.
function ExtractPingMs(const RawOutput: string): string;
var
  Output, Lower: string;
  Pos1, Skip, Start, Len: Integer;
begin
  Result := '-';
  // ping.exe пишет в OEM-кодировке: прочитанное как ANSI "время=" на русской
  // Windows не совпадало ни с одним образцом, и каждый ответ считался
  // потерянным. Английский вывод от перекодировки не меняется.
  Output := OemToString(RawOutput);
  Lower := LowerCase(Output);

  Pos1 := Pos('time=', Lower);
  Skip := Length('time=');
  if Pos1 = 0 then
  begin
    Pos1 := Pos('время=', Lower);
    Skip := Length('время=');
  end;

  if Pos1 > 0 then
  begin
    Start := Pos1 + Skip;
    Len := 0;
    while (Start + Len <= Length(Lower)) and CharInSet(Lower[Start + Len], ['0'..'9']) do
      Inc(Len);
    if Len > 0 then
      Result := Copy(Output, Start, Len);
    Exit;
  end;

  if (Pos('time<', Lower) > 0) or (Pos('время<', Lower) > 0) then
    Result := '<1';
end;

const
  // Настройки автоматического подключения через SoftEther (публичные узлы
  // VPN Gate работают через фиксированный хаб и служебную пару логин/пароль; SoftEther входит анонимно, пароль нужен для SSTP)
  SoftEtherHubName = 'VPNGATE';
  SoftEtherUser = 'vpn';
  SoftEtherPassword = 'vpn'; // SoftEther подключается анонимно (см. BuildSoftEtherAccountFile); пароль нужен для SSTP
  SoftEtherAccountName = 'MyVPNGateQuick'; // одно и то же имя переиспользуется под любой сервер
  SoftEtherNicName = 'VPN'; // имя виртуального адаптера по умолчанию у SoftEther VPN Client Manager
  VpnCmdPathCacheFile = 'vpncmd_path.txt';
  SoftEtherLogFile = 'softether_log.txt'; // журнал команд vpncmd при подключении (см. AppendSoftEtherLog)
  SstpConnectionName = 'MyVPNGate SSTP';  // имя VPN-подключения Windows, которое программа создаёт/переиспользует для SSTP
  VpnGateDomainSuffix = '.opengw.net';    // DNS-домен VPN Gate: короткое имя хоста из API + этот суффикс
  HostNamesFile = 'hostnames.txt';        // IP=имя хоста, сохраняется при обновлении списка (для SSTP)
  ServerProtocolsFile = 'server_protocols.txt'; // IP=флаги поддерживаемых протоколов (см. ParseVpnGatePageProtocols)
  VpnGatePageUrl = 'https://www.vpngate.net/en/';
  // Флаги поддерживаемых сервером протоколов (кроме OpenVPN, который есть в API у всех)
  ProtoSoftEther = 1; // SSL-VPN — собственный протокол SoftEther
  ProtoSstp = 2;      // MS-SSTP
  // Если рядом с программой лежит файл с этим именем — считаем его
  // официальным установщиком SoftEther VPN Client и предлагаем запустить
  // его сам, вместо того чтобы отправлять пользователя искать его в сети
  SoftEtherInstallerFile = 'SoftEtherClientSetup.exe';
  ServersUpdatedFile = 'servers_updated.txt'; // хранит дату/время последнего успешного обновления списка серверов
  AutoUpdateSettingsFile = 'autoupdate.ini';  // хранит настройки автообновления (включено/выключено, интервал)
  DefaultAutoUpdateMinutes = 30;
  DefaultKeepServersHours = 24;
  MaxKeepServersHours = 168; // неделя
  MaxParallelChecks = 40;    // столько проверок доступности идёт одновременно, остальные ждут в очереди
  DefaultPingGraphHost = '108.177.14.100'; // адрес Google, отвечающий на ping (8.8.8.8 в некоторых сетях молчит)
  DefaultPingGraphSeconds = 3;
  MinPingGraphSeconds = 1;
  MaxPingGraphSeconds = 60;
  MinAutoUpdateMinutes = 5;
  MaxAutoUpdateMinutes = 1440; // сутки
  FavoritesFile = 'favorites.txt';  // список избранных IP, по одному в строке
  RemovedServersFile = 'removed_servers.txt'; // IP серверов, удалённых пользователем, по одному в строке
  AllCountriesLabel = 'Все страны'; // пункт "без фильтра" в ComboCountry
  AutoStartRegKey = 'Software\Microsoft\Windows\CurrentVersion\Run';
  AutoStartValueName = 'MyVPNGate';

// Запускает внешний процесс, скрыто (без окна), и возвращает весь его
// стандартный вывод (stdout+stderr) одной строкой. Используется для вызова
// vpncmd.exe — своего готового аналога в VCL (наподобие TProcess) нет,
// поэтому напрямую через WinAPI (CreateProcess + анонимный pipe).
function RunProcessCapture(const CommandLine: string; TimeoutMs: Cardinal; out Output: string; out ExitCode: DWORD): Boolean;
var
  SecurityAttr: TSecurityAttributes;
  StdOutRead, StdOutWrite: THandle;
  StartupInfo: TStartupInfo;
  ProcessInfo: TProcessInformation;
  Buffer: array[0..4095] of AnsiChar;
  BytesRead: DWORD;
  CmdLine: string;
  WaitResult: DWORD;
begin
  Result := False;
  Output := '';
  ExitCode := DWORD(-1);
  StdOutWrite := 0;

  FillChar(SecurityAttr, SizeOf(SecurityAttr), 0);
  SecurityAttr.nLength := SizeOf(SecurityAttr);
  SecurityAttr.bInheritHandle := True;

  if not CreatePipe(StdOutRead, StdOutWrite, @SecurityAttr, 0) then Exit;
  try
    SetHandleInformation(StdOutRead, HANDLE_FLAG_INHERIT, 0);

    FillChar(StartupInfo, SizeOf(StartupInfo), 0);
    StartupInfo.cb := SizeOf(StartupInfo);
    StartupInfo.dwFlags := STARTF_USESTDHANDLES or STARTF_USESHOWWINDOW;
    StartupInfo.wShowWindow := SW_HIDE;
    StartupInfo.hStdOutput := StdOutWrite;
    StartupInfo.hStdError := StdOutWrite;
    StartupInfo.hStdInput := 0;

    CmdLine := CommandLine;
    UniqueString(CmdLine); // CreateProcess требует изменяемый буфер

    if not CreateProcess(nil, PChar(CmdLine), nil, nil, True,
         CREATE_NO_WINDOW, nil, nil, StartupInfo, ProcessInfo) then
      Exit;

    CloseHandle(StdOutWrite);
    StdOutWrite := 0;

    repeat
      if not ReadFile(StdOutRead, Buffer, SizeOf(Buffer) - 1, BytesRead, nil) or (BytesRead = 0) then
        Break;
      Buffer[BytesRead] := #0;
      Output := Output + string(AnsiString(PAnsiChar(@Buffer[0])));
    until False;

    WaitResult := WaitForSingleObject(ProcessInfo.hProcess, TimeoutMs);
    if WaitResult <> WAIT_OBJECT_0 then
      TerminateProcess(ProcessInfo.hProcess, 1);
    GetExitCodeProcess(ProcessInfo.hProcess, ExitCode);
    Result := True;

    CloseHandle(ProcessInfo.hProcess);
    CloseHandle(ProcessInfo.hThread);
  finally
    if StdOutWrite <> 0 then CloseHandle(StdOutWrite);
    CloseHandle(StdOutRead);
  end;
end;

// Вызывает "vpncmd.exe localhost /CLIENT /CMD <Args>" — управление локально
// установленным и уже запущенным SoftEther VPN Client.
//
// В Output возвращается ТОЛЬКО результат самой команды: vpncmd перед этим
// всегда печатает служебную шапку с версией и строкой
// 'Connected to VPN Client "localhost".' — она означает лишь то, что САМА
// утилита vpncmd подключилась к локальной службе, и никак не связана с
// состоянием VPN-сессии. Если её не отрезать, любой текстовый поиск слова
// "connected" (например, в AccountStatusGet) ложно сработает на эту шапку
// при любом вызове, вне зависимости от реального результата.
//
// ExitCode — код завершения самого vpncmd.exe: 0 при успехе команды, иначе
// код ошибки SoftEther. В отличие от текста ответа, он не зависит от языка
// интерфейса SoftEther, поэтому по нему надёжнее понять, что команда не
// выполнилась.
function RunVpnCmdEx(const VpnCmdExe, Args: string; out Output: string; out ExitCode: DWORD): Boolean;
var
  RawOutput: string;
  PromptPos: Integer;
const
  PromptMarker = 'VPN Client>';
begin
  Result := RunProcessCapture('"' + VpnCmdExe + '" localhost /CLIENT /CMD ' + Args, 15000, RawOutput, ExitCode);

  // "VPN Client>" — это приглашение, за которым vpncmd эхом печатает саму
  // команду, а после перевода строки уже идёт её реальный результат.
  // Отрезаем всё до конца этой строки, оставляя только результат.
  PromptPos := Pos(PromptMarker, RawOutput);
  if PromptPos > 0 then
  begin
    Output := Copy(RawOutput, PromptPos + Length(PromptMarker), MaxInt);
    PromptPos := Pos(#10, Output); // пропускаем остаток строки-эха самой команды
    if PromptPos > 0 then
      Output := Copy(Output, PromptPos + 1, MaxInt);
  end
  else
    Output := RawOutput;
end;

function RunVpnCmd(const VpnCmdExe, Args: string; out Output: string): Boolean;
var
  DummyExitCode: DWORD;
begin
  Result := RunVpnCmdEx(VpnCmdExe, Args, Output, DummyExitCode);
end;

// Журнал всех команд vpncmd при подключении и их ответов — рядом с
// программой, в softether_log.txt. Без него по одному статусу «не удалось
// подключиться» невозможно понять, на каком шаге и почему SoftEther отказал.
procedure AppendSoftEtherLog(const Text: string);
const
  MaxLogSize = 1024 * 1024; // чтобы журнал не рос бесконечно
var
  LogPath: string;
begin
  LogPath := ExtractFilePath(ParamStr(0)) + SoftEtherLogFile;
  try
    if FileExists(LogPath) and (TFile.GetSize(LogPath) > MaxLogSize) then
      TFile.Delete(LogPath);
    TFile.AppendAllText(LogPath,
      FormatDateTime('yyyy-mm-dd hh:nn:ss', Now) + '  ' + Text + sLineBreak, TEncoding.UTF8);
  except
    // журнал — только для диагностики, его сбой не должен мешать подключению
  end;
end;

// Сжимает ответ vpncmd в одну строку для статус-бара — обычно это
// "Error occurred. (Error code: N)" и строка с описанием ошибки
function CompactVpnCmdOutput(const Output: string): string;
const
  MaxLen = 200;
var
  Lines: TStringList;
  i: Integer;
  S: string;
begin
  Result := '';
  Lines := TStringList.Create;
  try
    Lines.Text := Output;
    for i := 0 to Lines.Count - 1 do
    begin
      S := Trim(Lines[i]);
      if (S = '') or (Pos('The command completed', S) = 1) then Continue;
      if Result <> '' then Result := Result + ' ';
      Result := Result + S;
    end;
  finally
    Lines.Free;
  end;
  if Length(Result) > MaxLen then
    Result := Copy(Result, 1, MaxLen) + '...';
end;

// Значение строки "Session Status |..." из ответа AccountStatusGet (например,
// "Retrying" или "Connecting") — '' если такой строки нет
function ExtractSessionStatus(const Output: string): string;
var
  Lines: TStringList;
  i, BarPos: Integer;
begin
  Result := '';
  Lines := TStringList.Create;
  try
    Lines.Text := Output;
    for i := 0 to Lines.Count - 1 do
    begin
      BarPos := Pos('|', Lines[i]);
      if (BarPos > 0) and (Pos('session status', LowerCase(Copy(Lines[i], 1, BarPos))) > 0) then
        Exit(Trim(Copy(Lines[i], BarPos + 1, MaxInt)));
    end;
  finally
    Lines.Free;
  end;
end;

// API VPN Gate (CSV) не говорит, какие протоколы кроме OpenVPN есть у
// сервера, а без SSL-VPN подключение через SoftEther невозможно в принципе
// (на практике таких около 20 из 100). Это видно только в таблице на главной
// странице vpngate.net: у каждого сервера в своей строке ссылка на
// инструкцию howto_softether.aspx (SSL-VPN поддерживается) и/или
// howto_sstp.aspx (MS-SSTP); у неподдерживаемого протокола ячейка пустая.
// Под ссылкой SSL-VPN указаны порты: "TCP: 443" и/или "UDP: Supported" —
// часть серверов принимает SoftEther только по UDP, а программа подключается
// по TCP, поэтому ProtoSoftEther ставим только при наличии "TCP: ".
// IP в строке — в <span style="font-size: 10pt;">. Возвращает число разобранных серверов.
// Текст после Marker (начиная с позиции From) до ближайшего '<' — '' если нет
function TextAfter(const S, Marker: string; From: Integer = 1): string;
var
  P, E: Integer;
begin
  Result := '';
  P := Pos(Marker, S, From);
  if P = 0 then Exit;
  Inc(P, Length(Marker));
  E := Pos('<', S, P);
  if E = 0 then E := Length(S) + 1;
  Result := Trim(Copy(S, P, E - P));
end;

// Дополнительно (если ServerLines/HostNames не nil) собирает серверы, у
// которых есть SoftEther по TCP, в том же формате строки, что и FMasterList
// (IP,Порт,Страна,Пинг,Скорость,TCP,Ожидание), и их имена хостов. На странице
// бывают серверы без OpenVPN — в API (/api/iphone/) их нет вовсе.
function ParseVpnGatePageProtocols(const Html: string; Dest: TDictionary<string, Integer>;
  ServerLines: TStrings = nil; HostNames: TDictionary<string, string> = nil): Integer;
const
  RowStart = '<tr';
  IpMarker = '<span style="font-size: 10pt;">';
var
  RowPos, NextPos, IpPos, IpEnd, Flags, CellPos, CellEnd, P: Integer;
  Row, IP, Cell, TcpPort, Country, HostName, PingStr, SpeedRaw, SpeedStr: string;
begin
  Result := 0;
  RowPos := Pos(RowStart, Html);
  while RowPos > 0 do
  begin
    NextPos := Pos(RowStart, Html, RowPos + Length(RowStart));
    if NextPos > 0 then
      Row := Copy(Html, RowPos, NextPos - RowPos)
    else
      Row := Copy(Html, RowPos, MaxInt);

    IpPos := Pos(IpMarker, Row);
    if IpPos > 0 then
    begin
      Inc(IpPos, Length(IpMarker));
      IpEnd := Pos('<', Row, IpPos);
      if IpEnd > IpPos then
      begin
        IP := Trim(Copy(Row, IpPos, IpEnd - IpPos));
        // Только строки серверов: в остальных таблицах страницы такого IP нет
        if (IP <> '') and (Pos('.', IP) > 0) and CharInSet(IP[1], ['0'..'9']) then
        begin
          Flags := 0;
          TcpPort := '';
          CellPos := Pos('howto_softether.aspx', Row);
          if CellPos > 0 then
          begin
            CellEnd := Pos('</td>', Row, CellPos);
            if CellEnd = 0 then CellEnd := Length(Row) + 1;
            Cell := Copy(Row, CellPos, CellEnd - CellPos);
            TcpPort := TextAfter(Cell, 'TCP: ');
            if StrToIntDef(TcpPort, 0) > 0 then
              Flags := Flags or ProtoSoftEther
            else
              TcpPort := '';
          end;
          if Pos('howto_sstp.aspx', Row) > 0 then Flags := Flags or ProtoSstp;
          Dest.AddOrSetValue(IP, Flags);
          Inc(Result);

          if Assigned(ServerLines) and (TcpPort <> '') then
          begin
            // Страна — текст первой ячейки после флага: "...><br>Japan</td>"
            Country := 'Unknown';
            P := Pos('</td>', Row);
            if P > 0 then
            begin
              Cell := Copy(Row, 1, P - 1);
              Country := Trim(Copy(Cell, LastDelimiter('>', Cell) + 1, MaxInt));
              if Country = '' then Country := 'Unknown';
            end;
            // Пинг: "Ping: <b>16 ms</b>"; скорость: "<span ...>179.32 Mbps</span>"
            PingStr := TextAfter(Row, 'Ping: <b>');
            PingStr := Trim(StringReplace(PingStr, 'ms', '', []));
            if StrToIntDef(PingStr, -1) < 0 then PingStr := '-';
            SpeedStr := '-';
            P := Pos(' Mbps<', Row);
            if P > 0 then
            begin
              SpeedRaw := Copy(Row, 1, P - 1);
              SpeedRaw := StringReplace(Copy(SpeedRaw, LastDelimiter('>', SpeedRaw) + 1, MaxInt),
                ',', '', [rfReplaceAll]); // "1,234.5" -> "1234.5"
              // Тот же вид, что даёт API-разбор: целая часть и один знак после точки
              if Pos('.', SpeedRaw) > 0 then
                SpeedRaw := Copy(SpeedRaw, 1, Pos('.', SpeedRaw) + 1);
              if (SpeedRaw <> '') and CharInSet(SpeedRaw[1], ['0'..'9']) then
                SpeedStr := SpeedRaw;
            end;
            ServerLines.Add(IP + ',' + TcpPort + ',' + Country + ',' + PingStr + ',' +
              SpeedStr + ',TCP,Ожидание');
            // Имя хоста — первая надпись размером 9pt в строке (xxx.opengw.net)
            HostName := TextAfter(Row, '<span style="font-size: 9pt;">');
            if Assigned(HostNames) and (Pos('.opengw.net', HostName) > 0) then
              HostNames.AddOrSetValue(IP, HostName);
          end;
        end;
      end;
    end;
    RowPos := NextPos;
  end;
end;

// Строки собственного журнала SoftEther VPN Client (client_log\client_ГГГГММДД.log
// в папке установки, рядом с vpncmd.exe), записанные начиная с момента Since.
// Только там видна настоящая причина неудачи: vpncmd в AccountStatusGet
// показывает лишь "Retrying" или — после того как SoftEther сам прекратил
// попытки — "not connected" (код 37), без объяснения почему.
// LastError — последняя строка с ошибкой, без метки времени ('' если нет).
function ReadSoftEtherClientLog(const VpnCmdPath: string; Since: TDateTime; out LastError: string): string;
const
  MaxTailBytes = 65536; // журнал за день бывает большим — нужен только хвост
  MaxLines = 30;
var
  LogPath, SinceStr, Line: string;
  FS: TFileStream;
  Bytes: TBytes;
  Lines, Picked: TStringList;
  i: Integer;
begin
  Result := '';
  LastError := '';
  LogPath := ExtractFilePath(VpnCmdPath) + 'client_log\client_' + FormatDateTime('yyyymmdd', Since) + '.log';
  if not FileExists(LogPath) then Exit;
  SinceStr := FormatDateTime('yyyy-mm-dd hh:nn:ss', Since);

  Lines := TStringList.Create;
  Picked := TStringList.Create;
  try
    try
      // SoftEther держит файл открытым на запись — читаем без блокировки
      FS := TFileStream.Create(LogPath, fmOpenRead or fmShareDenyNone);
      try
        if FS.Size > MaxTailBytes then
          FS.Position := FS.Size - MaxTailBytes;
        SetLength(Bytes, FS.Size - FS.Position);
        if Length(Bytes) > 0 then
          FS.ReadBuffer(Bytes[0], Length(Bytes));
      finally
        FS.Free;
      end;
      Lines.Text := TEncoding.UTF8.GetString(Bytes);
    except
      Exit;
    end;

    // Строки журнала начинаются с метки "ГГГГ-ММ-ДД чч:мм:сс.ммм" — сравнение
    // строк в этом формате совпадает с хронологическим
    for i := 0 to Lines.Count - 1 do
    begin
      Line := Lines[i];
      if (Length(Line) >= 19) and (Copy(Line, 1, 19) >= SinceStr) then
      begin
        Picked.Add(Line);
        if Pos('rror', Line) > 0 then
        begin
          LastError := Trim(Copy(Line, 24, MaxInt)); // без "ГГГГ-ММ-ДД чч:мм:сс.ммм "
          // Строка вида 'VPN Connection Setting "...": The connection has been
          // either disconnected or it failed. Cause: <причина>' — в статус-бар
          // влезает только начало, а важна именно причина
          if Pos('Cause:', LastError) > 0 then
            LastError := Trim(Copy(LastError, Pos('Cause:', LastError) + Length('Cause:'), MaxInt));
        end;
      end;
    end;
    while Picked.Count > MaxLines do
      Picked.Delete(0);
    Result := Trim(Picked.Text);
  finally
    Picked.Free;
    Lines.Free;
  end;
end;

// Собирает файл настроек VPN-подключения SoftEther Client в его собственном
// текстовом формате (том же, что даёт "AccountExport") и импортирует его
// через AccountImport — так надёжнее, чем собирать аккаунт командами
// AccountSet/AccountCreate/AccountDetailSet: у них просто нет параметра для
// NoUdpAcceleration (в интерфейсе — галка "Disable NAT-T"), а без него, как
// выяснилось на практике, подключение к публичным узлам VPN Gate не
// проходит. Значения ниже (кроме Hostname/Port) списаны с реально рабочего,
// вручную настроенного подключения.
function BuildSoftEtherAccountFile(const IP: string; APort: Integer): string;
begin
  Result :=
    '# VPN Client VPN Connection Setting File' + sLineBreak +
    '# Сгенерировано MyVPNGate' + sLineBreak +
    sLineBreak +
    'declare root' + sLineBreak +
    '{' + sLineBreak +
    '        bool CheckServerCert false' + sLineBreak +
    '        uint64 CreateDateTime 0' + sLineBreak +
    '        uint64 LastConnectDateTime 0' + sLineBreak +
    '        bool StartupAccount false' + sLineBreak +
    '        uint64 UpdateDateTime 0' + sLineBreak +
    sLineBreak +
    '        declare ClientAuth' + sLineBreak +
    '        {' + sLineBreak +
    // AuthType 0 — анонимная авторизация, как у встроенного в SoftEther
    // плагина «VPN Gate Public VPN Relay Servers»: на практике с ней
    // подключались серверы, которые с паролем vpn/vpn не подключались
    '                uint AuthType 0' + sLineBreak +
    '                string Username ' + SoftEtherUser + sLineBreak +
    '        }' + sLineBreak +
    '        declare ClientOption' + sLineBreak +
    '        {' + sLineBreak +
    '                string AccountName ' + SoftEtherAccountName + sLineBreak +
    '                uint AdditionalConnectionInterval 1' + sLineBreak +
    '                uint ConnectionDisconnectSpan 0' + sLineBreak +
    '                string DeviceName ' + SoftEtherNicName + sLineBreak +
    '                bool DisableQoS false' + sLineBreak +
    '                bool HalfConnection false' + sLineBreak +
    '                bool HideNicInfoWindow false' + sLineBreak +
    '                bool HideStatusWindow false' + sLineBreak +
    '                string Hostname ' + IP + '/tcp' + sLineBreak +
    '                string HubName ' + SoftEtherHubName + sLineBreak +
    '                uint MaxConnection 1' + sLineBreak +
    '                bool NoRoutingTracking false' + sLineBreak +
    '                bool NoTls1 false' + sLineBreak +
    '                bool NoUdpAcceleration false' + sLineBreak +
    '                uint NumRetry 4294967295' + sLineBreak +
    '                uint Port ' + IntToStr(APort) + sLineBreak +
    '                uint PortUDP 0' + sLineBreak +
    '                string ProxyName $' + sLineBreak +
    '                byte ProxyPassword $' + sLineBreak +
    '                uint ProxyPort 0' + sLineBreak +
    '                uint ProxyType 0' + sLineBreak +
    '                string ProxyUsername $' + sLineBreak +
    '                bool RequireBridgeRoutingMode false' + sLineBreak +
    '                bool RequireMonitorMode false' + sLineBreak +
    '                uint RetryInterval 15' + sLineBreak +
    '                bool UseCompress false' + sLineBreak +
    '                bool UseEncrypt true' + sLineBreak +
    '        }' + sLineBreak +
    '}' + sLineBreak;
end;

// Настройка VPN-подключения через vpncmd (даже к уже существующему аккаунту)
// требует повышенных прав — без них AccountCreate/AccountSet у SoftEther
// Client Service молча ничего не сохраняют. Проверяем реальную elevation
// текущего процесса через его токен доступа (а не просто членство в группе
// администраторов — оно не отражает, повышен ли токен сейчас).
function IsRunningElevated: Boolean;
var
  TokenHandle: THandle;
  Elevation: TTokenElevation;
  ReturnLength: DWORD;
begin
  Result := False;
  if OpenProcessToken(GetCurrentProcess, TOKEN_QUERY, TokenHandle) then
  begin
    try
      if GetTokenInformation(TokenHandle, TokenElevation, @Elevation, SizeOf(Elevation), ReturnLength) then
        Result := Elevation.TokenIsElevated <> 0;
    finally
      CloseHandle(TokenHandle);
    end;
  end;
end;

// Перезапускает саму программу от имени администратора (через UAC-запрос
// "runas") и завершает текущий, неповышенный процесс. Если пользователь
// отменит запрос UAC, ShellExecuteEx вернёт False и ничего не произойдёт —
// текущий процесс продолжает работать как есть.
procedure RelaunchElevated;
var
  SEI: TShellExecuteInfo;
begin
  FillChar(SEI, SizeOf(SEI), 0);
  SEI.cbSize := SizeOf(SEI);
  SEI.fMask := SEE_MASK_DEFAULT;
  SEI.lpVerb := 'runas';
  SEI.lpFile := PChar(ParamStr(0));
  SEI.lpDirectory := PChar(ExtractFilePath(ParamStr(0)));
  SEI.nShow := SW_SHOWNORMAL;
  if ShellExecuteEx(@SEI) then
    Application.Terminate;
end;

// Автозапуск с Windows — обычный ключ Run в реестре текущего пользователя
// (не требует прав администратора, в отличие от HKLM). Сам факт наличия
// значения в реестре и есть текущее состояние настройки — отдельно на диске
// её не храним, чтобы не разъезжались два источника истины.
function IsAutoStartEnabled: Boolean;
var
  Reg: TRegistry;
begin
  Result := False;
  Reg := TRegistry.Create(KEY_READ);
  try
    Reg.RootKey := HKEY_CURRENT_USER;
    if Reg.OpenKeyReadOnly(AutoStartRegKey) then
      Result := Reg.ValueExists(AutoStartValueName);
  finally
    Reg.Free;
  end;
end;

procedure SetAutoStartEnabled(Enable: Boolean);
var
  Reg: TRegistry;
begin
  Reg := TRegistry.Create(KEY_WRITE);
  try
    Reg.RootKey := HKEY_CURRENT_USER;
    if Reg.OpenKey(AutoStartRegKey, True) then
    begin
      if Enable then
        // /minimized — при запуске сразу прячемся в трей, а не открываем окно
        Reg.WriteString(AutoStartValueName, '"' + ParamStr(0) + '" /minimized')
      else if Reg.ValueExists(AutoStartValueName) then
        Reg.DeleteValue(AutoStartValueName);
    end;
  finally
    Reg.Free;
  end;
end;

{ TSoftEtherThread }

constructor TSoftEtherThread.Create(AForm: TForm1; AAction: TSoftEtherAction;
  const AServerIP: string; AServerPort: Integer);
begin
  inherited Create(False);
  FreeOnTerminate := True;
  FForm := AForm;
  FAction := AAction;
  FServerIP := AServerIP;
  FServerPort := AServerPort;
  // Конструктор вызывается из главного потока, так что счётчик меняется
  // только здесь, без гонок
  Inc(AForm.FSoftEtherAttemptId);
  FAttemptId := AForm.FSoftEtherAttemptId;
end;

// Запущена ли после этой попытки новая (подключение к другому серверу или
// отключение). Новая попытка первым делом делает AccountDisconnect, и без
// этой проверки старый поток видел в AccountStatusGet «not connected»
// (код 37) и сообщал ошибку уже про СВОЙ сервер — в статус-баре оказывалась
// чужая ошибка, а в каскаде ещё и запускался лишний шаг перебора.
function TSoftEtherThread.Superseded: Boolean;
begin
  Result := FAttemptId <> FForm.FSoftEtherAttemptId;
end;

procedure TSoftEtherThread.SyncStatus;
begin
  if Superseded then Exit;
  FForm.SetVpnStatusText(FStatusText);
end;

procedure TSoftEtherThread.SyncConnectedIP;
begin
  if Superseded then Exit;
  FForm.SetConnectedServerIP(FConnectedIP);
end;

procedure TSoftEtherThread.SyncConnectFailed;
begin
  if Superseded then Exit;
  FForm.SetVpnStatusText(FStatusText);
  FForm.HandleConnectAttemptFailed(FServerIP, FFailReason, FFatal);
end;

// Ошибка 43 при AccountConnect: виртуальный адаптер занят другим
// подключением SoftEther (например, созданным вручную в Client Manager или
// встроенным плагином VPN Gate). Раз пользователь сам запустил подключение
// из программы, отключаем все другие активные подключения SoftEther.
procedure TSoftEtherThread.DisconnectOtherAccounts;
var
  Output, Line, Name: string;
  Lines: TStringList;
  i, Bar: Integer;
begin
  RunCmd('AccountList', Output);
  Lines := TStringList.Create;
  try
    Lines.Text := Output;
    Name := '';
    for i := 0 to Lines.Count - 1 do
    begin
      Line := Lines[i];
      Bar := Pos('|', Line);
      if Bar = 0 then Continue;
      // Пары строк "VPN Connection Setting Name |<имя>" и "Status |<состояние>"
      if Pos('connection setting name', LowerCase(Copy(Line, 1, Bar))) > 0 then
        Name := Trim(Copy(Line, Bar + 1, MaxInt))
      else if (Name <> '') and (Pos('status', LowerCase(Copy(Line, 1, Bar))) > 0) then
      begin
        if (not SameText(Name, SoftEtherAccountName)) and
           (not SameText(Trim(Copy(Line, Bar + 1, MaxInt)), 'Offline')) then
          RunCmd('AccountDisconnect "' + Name + '"', Output);
        Name := '';
      end;
    end;
  finally
    Lines.Free;
  end;
end;

// Выполняет команду vpncmd и пишет её вместе с ответом и кодом завершения в
// журнал (см. AppendSoftEtherLog). LogOutput = False — только для частого
// опроса статуса, чтобы журнал не забивался одинаковыми ответами.
function TSoftEtherThread.RunCmd(const Args: string; out Output: string; LogOutput: Boolean): DWORD;
begin
  if not RunVpnCmdEx(FForm.FVpnCmdPath, Args, Output, Result) then
  begin
    Result := DWORD(-1);
    AppendSoftEtherLog('> ' + Args + '  —  не удалось запустить vpncmd.exe (' + FForm.FVpnCmdPath + ')');
    Exit;
  end;
  if LogOutput then
    AppendSoftEtherLog('> ' + Args + '  [код ' + IntToStr(Integer(Result)) + ']' + sLineBreak + Trim(Output));
end;

procedure TSoftEtherThread.Execute;
var
  Output, LowerOutput, ConfigPath, LastStatusOutput, SessionStatus, ErrorText: string;
  ClientLog, ClientLogError: string;
  ConnectStartedAt: TDateTime;
  Attempt: Integer;
  ExitCode: DWORD;
  Connected, Failed: Boolean;
begin
  if FForm.FVpnCmdPath = '' then
  begin
    FStatusText := 'VPN: vpncmd.exe не найден';
    Synchronize(SyncStatus);
    Exit;
  end;

  if FAction = seaDisconnect then
  begin
    FStatusText := 'VPN: отключение...';
    Synchronize(SyncStatus);
    AppendSoftEtherLog('=== Отключение ===');
    RunCmd('AccountDisconnect ' + SoftEtherAccountName, Output);
    FStatusText := 'VPN: отключено';
    Synchronize(SyncStatus);
    FConnectedIP := '';
    Synchronize(SyncConnectedIP);
    Exit;
  end;

  // seaConnect — прежняя сессия (если была) сейчас будет разорвана, снимаем
  // отметку с той строки сразу, не дожидаясь результата новой попытки
  FConnectedIP := '';
  Synchronize(SyncConnectedIP);

  FStatusText := 'VPN: настройка подключения к ' + FServerIP + '...';
  Synchronize(SyncStatus);

  AppendSoftEtherLog('=== Подключение к ' + FServerIP + ':' + IntToStr(FServerPort) + ' ===');

  // На случай, если уже была активна предыдущая попытка/сессия
  RunCmd('AccountDisconnect ' + SoftEtherAccountName, Output);

  // Всегда пересоздаём аккаунт заново через импорт файла настроек (а не
  // AccountSet/AccountCreate) — так гарантированно выставляются ВСЕ нужные
  // параметры, включая NoUdpAcceleration (см. BuildSoftEtherAccountFile).
  // Сначала удаляем прежнюю версию — если её не было, ошибка безвредна.
  RunCmd('AccountDelete ' + SoftEtherAccountName, Output);
  if Superseded then Exit;

  ConfigPath := ExtractFilePath(ParamStr(0)) + 'softether_account.vpn';
  try
    TFile.WriteAllText(ConfigPath, BuildSoftEtherAccountFile(FServerIP, FServerPort), TEncoding.ASCII);
  except
    on E: Exception do
    begin
      FStatusText := 'VPN: не удалось подготовить файл настроек (' + E.Message + ')';
      AppendSoftEtherLog(FStatusText);
      Synchronize(SyncStatus);
      Exit;
    end;
  end;

  // Раньше результаты этих команд никак не проверялись: если, например,
  // импорт не прошёл, программа всё равно минуту ждала подключения и
  // сообщала лишь «не удалось подключиться» — без единого намёка на причину.
  // Теперь при ошибке любого шага сразу показываем ответ самого SoftEther.
  // Такая ошибка — не проблема конкретного сервера (она повторится на любом),
  // поэтому каскад перебора серверов на ней не продолжаем (SyncStatus, а не
  // SyncConnectFailed).
  ExitCode := RunCmd('AccountImport "' + ConfigPath + '"', Output);
  if Superseded then Exit;
  if ExitCode <> 0 then
  begin
    FStatusText := 'VPN: SoftEther не принял настройки подключения: ' + CompactVpnCmdOutput(Output);
    FFailReason := CompactVpnCmdOutput(Output);
    FFatal := True;
    // Раньше тут был просто выход — «Быстрое подключение» так и висело на
    // первом сервере, не узнав о неудаче
    Synchronize(SyncConnectFailed);
    Exit;
  end;

  // Время начала — чтобы потом взять из журнала SoftEther только строки этой
  // попытки. С запасом в секунду: метки журнала и Now могут чуть разойтись.
  ConnectStartedAt := Now - 1 / SecsPerDay;
  ExitCode := RunCmd('AccountConnect ' + SoftEtherAccountName, Output);
  if Superseded then Exit;
  if ExitCode = 43 then
  begin
    // Адаптер занят другим подключением SoftEther — освобождаем и пробуем ещё раз
    FStatusText := 'VPN: адаптер SoftEther занят другим подключением — отключаю его...';
    Synchronize(SyncStatus);
    DisconnectOtherAccounts;
    if Superseded then Exit;
    ExitCode := RunCmd('AccountConnect ' + SoftEtherAccountName, Output);
    if Superseded then Exit;
  end;
  if ExitCode <> 0 then
  begin
    FStatusText := 'VPN: SoftEther не запустил подключение: ' + CompactVpnCmdOutput(Output);
    FFailReason := CompactVpnCmdOutput(Output);
    FFatal := True;
    Synchronize(SyncConnectFailed);
    Exit;
  end;

  FStatusText := 'VPN: подключение к ' + FServerIP + '...';
  Synchronize(SyncStatus);

  Connected := False;
  Failed := False;
  ErrorText := '';
  SessionStatus := '';
  LastStatusOutput := '';
  // Ждём подключения до ~60 секунд: на практике SoftEther иногда успевает
  // подключиться уже ПОСЛЕ того, как здесь заканчивалось время ожидания
  // (20с оказалось мало — Client Manager показывал Connected, а мы уже
  // сообщали таймаут)
  for Attempt := 1 to 60 do
  begin
    Sleep(1000);
    if Superseded then
    begin
      AppendSoftEtherLog('Попытка подключения к ' + FServerIP + ' прервана новой попыткой');
      Exit;
    end;
    ExitCode := RunCmd('AccountStatusGet ' + SoftEtherAccountName, Output, False);
    if Superseded then Exit; // ответ мог относиться уже к новой попытке
    // В журнал — только когда ответ изменился, а не 60 одинаковых копий
    if Output <> LastStatusOutput then
    begin
      AppendSoftEtherLog('> AccountStatusGet ' + SoftEtherAccountName + '  [код ' +
        IntToStr(Integer(ExitCode)) + ', ' + IntToStr(Attempt) + ' с]' + sLineBreak + Trim(Output));
      LastStatusOutput := Output;
    end;
    LowerOutput := LowerCase(Output);
    if (ExtractSessionStatus(Output) <> '') and (ExtractSessionStatus(Output) <> SessionStatus) then
    begin
      SessionStatus := ExtractSessionStatus(Output);
      // Показываем живой статус SoftEther: "Retrying" уже через секунду —
      // значит, первое же соединение с сервером не удалось, и SoftEther
      // пробует снова (раз в RetryInterval секунд)
      FStatusText := 'VPN: подключение к ' + FServerIP + '... (SoftEther: ' + SessionStatus + ')';
      Synchronize(SyncStatus);
    end;

    // Реальный текст успешного статуса (проверено по живому выводу
    // AccountStatusGet) — не "Connected", а:
    //   Session Status |Connection Completed (Session Established)
    // Проверка на голое "connected" тут в принципе не могла сработать —
    // "Connection" и "Connected" разные слова, подстрока не совпадает.
    if (Pos('connection completed', LowerOutput) > 0) or
       (Pos('session established', LowerOutput) > 0) then
    begin
      Connected := True;
      Break;
    end;

    if (ExitCode <> 0) or (Pos('error occurred', LowerOutput) > 0) or
       (Pos('connection failed', LowerOutput) > 0) then
    begin
      Failed := True;
      ErrorText := CompactVpnCmdOutput(Output);
      Break;
    end;

    // "Retrying" — значит, первая попытка уже провалилась. Если причина уже
    // есть в журнале SoftEther, ждать минуту бессмысленно: следующие попытки
    // к тому же серверу на практике падают с той же ошибкой — сразу
    // сообщаем о неудаче (и каскад быстрее переходит к следующему серверу)
    if SameText(SessionStatus, 'Retrying') then
    begin
      ReadSoftEtherClientLog(FForm.FVpnCmdPath, ConnectStartedAt, ClientLogError);
      if ClientLogError <> '' then
      begin
        Failed := True;
        ErrorText := ClientLogError;
        RunCmd('AccountDisconnect ' + SoftEtherAccountName, Output); // не даём SoftEther повторять в фоне
        Break;
      end;
    end;
  end;

  if Connected then
  begin
    FStatusText := 'VPN: подключено к ' + FServerIP;
    AppendSoftEtherLog(FStatusText);
    FConnectedIP := FServerIP;
    Synchronize(SyncConnectedIP);
    Synchronize(SyncStatus);
  end
  else
  begin
    if Failed then
      FStatusText := 'VPN: ошибка подключения к ' + FServerIP + ': ' + ErrorText
    else
    begin
      FStatusText := 'VPN: не удалось подключиться к ' + FServerIP + ' за отведённое время';
      if SessionStatus <> '' then
        FStatusText := FStatusText + ' (статус SoftEther: ' + SessionStatus + ')';
      // Иначе SoftEther продолжит бесконечно переподключаться к этому
      // серверу в фоне (NumRetry в настройках — без ограничения)
      RunCmd('AccountDisconnect ' + SoftEtherAccountName, Output);
    end;

    // Настоящая причина — в журнале самого SoftEther Client. Особенно важно
    // для кода 37 ("not connected") через пару секунд после старта: он
    // значит лишь, что SoftEther сам бросил попытку, а не почему.
    ClientLog := ReadSoftEtherClientLog(FForm.FVpnCmdPath, ConnectStartedAt, ClientLogError);
    if ClientLog <> '' then
      AppendSoftEtherLog('Журнал SoftEther Client за эту попытку:' + sLineBreak + ClientLog);
    if ClientLogError <> '' then
      FStatusText := 'VPN: ошибка подключения к ' + FServerIP + ' — SoftEther: ' + ClientLogError;

    if ClientLogError <> '' then
      FFailReason := ClientLogError
    else if Failed then
      FFailReason := ErrorText
    else if SessionStatus <> '' then
      FFailReason := 'не подключился за 60 с (статус SoftEther: ' + SessionStatus + ')'
    else
      FFailReason := 'не подключился за 60 с';

    AppendSoftEtherLog(FStatusText);
    // Сообщаем форме именно о НЕУДАЧЕ этой попытки (в отличие от текста
    // статуса, который просто отображается) — если подключение шло через
    // каскад (см. TForm1.StartCascadeConnect), форма сама попробует
    // следующий по списку сервер вместо того, чтобы просто сдаться на
    // первом же "протухшем" узле.
    Synchronize(SyncConnectFailed);
  end;
end;

{ TGraphPingThread }

constructor TGraphPingThread.Create(AForm: TForm1; const ATarget: string);
begin
  inherited Create(False);
  FreeOnTerminate := True;
  FForm := AForm;
  FTarget := ATarget;
end;

procedure TGraphPingThread.SyncResult;
begin
  FForm.HandleGraphPing(FTarget, FPingText);
end;

procedure TGraphPingThread.Execute;
var
  Output: string;
  ExitCode: DWORD;
begin
  // Время ответа берём из текста, а не из кода завершения: ping.exe отдаёт 0
  // и на «Заданный узел недоступен», где времени ответа нет
  RunProcessCapture('ping -n 1 -w 2000 ' + FTarget, 5000, Output, ExitCode);
  FPingText := ExtractPingMs(Output);
  Synchronize(SyncResult);
end;

{ TSstpThread }

constructor TSstpThread.Create(AForm: TForm1; AAction: TSstpAction; const AServerIP, AServerAddress: string);
begin
  inherited Create(False);
  FreeOnTerminate := True;
  FForm := AForm;
  FAction := AAction;
  FServerIP := AServerIP;
  FServerAddress := AServerAddress;
  Inc(AForm.FSstpAttemptId);
  FAttemptId := AForm.FSstpAttemptId;
end;

function TSstpThread.Superseded: Boolean;
begin
  Result := FAttemptId <> FForm.FSstpAttemptId;
end;

procedure TSstpThread.SyncStatus;
begin
  if Superseded then Exit;
  FForm.SetVpnStatusText(FStatusText);
end;

procedure TSstpThread.SyncConnected;
begin
  if Superseded then Exit;
  FForm.FSstpInUse := FInProgress or (FConnectedIP <> '');
  FForm.SetConnectedServerIP(FConnectedIP);
  FForm.SetVpnStatusText(FStatusText);
  // Итог ручного SSTP-подключения показываем и окном — иначе неудачу легко
  // не заметить в статус-баре и решить, что «ничего не происходит»
  if (FAction = ssaConnect) and not FInProgress then
  begin
    if FConnectedIP <> '' then
      MessageDlg(FStatusText, mtInformation, [mbOK], 0)
    else
      MessageDlg(FStatusText, mtWarning, [mbOK], 0);
  end;
end;

// Расшифровка кода завершения rasdial.exe (это код ошибки RAS Windows).
// Сам текст ответа rasdial — в OEM-кодировке консоли и на языке Windows,
// поэтому полагаемся на код, а не на текст.
function DescribeRasError(Code: DWORD): string;
begin
  case Code of
    691: Result := 'сервер отклонил логин/пароль';
    800, 809: Result := 'сервер не ответил по SSTP — порт закрыт или соединение блокируется по пути';
    868: Result := 'не удалось найти адрес сервера по имени (DNS)';
    651, 720: Result := 'ошибка VPN-адаптера Windows';
    $80092013: Result := 'Windows не смогла проверить отзыв сертификата сервера. ' +
      'Обычно помогает параметр реестра HKLM\SYSTEM\CurrentControlSet\Services\SstpSvc\Parameters, ' +
      'DWORD NoCertRevocationCheck = 1 (нужны права администратора), затем повторить';
    $800B0109, $800B010F: Result := 'сертификат сервера не принят Windows';
    $800B0101: Result := 'сертификат сервера просрочен (или на компьютере неверные дата/время) — ' +
      'это проблема конкретного сервера, попробуйте другой';
    // Сетевые ошибки Winsock, которые Windows отдаёт как HRESULT $8007xxxx
    $8007274D: Result := 'сервер отказал в соединении на этом порту — SSTP он не принимает, попробуйте другой сервер';
    $8007274C: Result := 'сервер не ответил (таймаут)';
    $80072746: Result := 'соединение сброшено — сервер или что-то по пути оборвали его';
  else
    Result := 'код ошибки ' + IntToStr(Code);
  end;
end;

procedure TSstpThread.Execute;
var
  Output, Cmd: string;
  ExitCode: DWORD;
begin
  if FAction = ssaDisconnect then
  begin
    FStatusText := 'VPN: отключение SSTP...';
    Synchronize(SyncStatus);
    AppendSoftEtherLog('=== SSTP: отключение ===');
    RunProcessCapture('rasdial "' + SstpConnectionName + '" /disconnect', 30000, Output, ExitCode);
    AppendSoftEtherLog('> rasdial /disconnect  [код ' + IntToStr(Integer(ExitCode)) + ']');
    FStatusText := 'VPN: отключено';
    FConnectedIP := '';
    Synchronize(SyncConnected);
    Exit;
  end;

  FConnectedIP := '';
  FInProgress := True;
  FStatusText := 'VPN: настройка SSTP-подключения к ' + FServerAddress + '...';
  Synchronize(SyncConnected);
  FInProgress := False; // все следующие SyncConnected — уже итог попытки
  AppendSoftEtherLog('=== SSTP: подключение к ' + FServerAddress + ' (' + FServerIP + ') ===');

  // Прежнее подключение (если было) — опускаем, иначе Windows не даст
  // пересоздать его с новым адресом сервера
  RunProcessCapture('rasdial "' + SstpConnectionName + '" /disconnect', 30000, Output, ExitCode);
  if Superseded then Exit;

  // Пересоздаём подключение Windows с нужным сервером. Без -AllUserConnection
  // оно создаётся для текущего пользователя и прав администратора не требует.
  Cmd := 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "' +
    'Remove-VpnConnection -Name ''' + SstpConnectionName + ''' -Force -ErrorAction SilentlyContinue; ' +
    'Add-VpnConnection -Name ''' + SstpConnectionName + ''' -ServerAddress ''' + FServerAddress + ''' ' +
    '-TunnelType Sstp -AuthenticationMethod MSChapv2 -EncryptionLevel Required ' +
    '-RememberCredential -Force -ErrorAction Stop"';
  RunProcessCapture(Cmd, 60000, Output, ExitCode);
  AppendSoftEtherLog('> Add-VpnConnection ' + FServerAddress + '  [код ' + IntToStr(Integer(ExitCode)) + ']' +
    sLineBreak + Trim(Output));
  if Superseded then Exit;
  if ExitCode <> 0 then
  begin
    FStatusText := 'VPN: не удалось создать SSTP-подключение Windows (подробности в ' + SoftEtherLogFile + ')';
    Synchronize(SyncConnected);
    Exit;
  end;

  FStatusText := 'VPN: подключение по SSTP к ' + FServerAddress + '...';
  Synchronize(SyncStatus);

  // rasdial ждёт, пока подключение установится или окончательно не удастся
  RunProcessCapture(Format('rasdial "%s" %s %s', [SstpConnectionName, SoftEtherUser, SoftEtherPassword]),
    120000, Output, ExitCode);
  AppendSoftEtherLog('> rasdial ' + SstpConnectionName + '  [код ' + IntToStr(Integer(ExitCode)) + ']' +
    sLineBreak + Trim(OemToString(Output)));
  if Superseded then Exit;

  if ExitCode = 0 then
  begin
    FConnectedIP := FServerIP;
    FStatusText := 'VPN: подключено по SSTP к ' + FServerIP;
  end
  else
    FStatusText := 'VPN: SSTP-подключение к ' + FServerAddress + ' не удалось: ' + DescribeRasError(ExitCode);
  AppendSoftEtherLog(FStatusText);
  Synchronize(SyncConnected);
end;

{ TConnectionMonitorThread }

constructor TConnectionMonitorThread.Create(AForm: TForm1; const ATargetIP: string; AGeneration: Integer; AViaSstp: Boolean);
begin
  FViaSstp := AViaSstp;
  inherited Create(False);
  FreeOnTerminate := True;
  FForm := AForm;
  FTargetIP := ATargetIP;
  FGeneration := AGeneration;
end;

procedure TConnectionMonitorThread.SyncResult;
begin
  // Пока проверка шла в фоне, могли успеть отключиться/переподключиться —
  // тогда это уже не то соединение, к которому относится результат
  if FGeneration <> FForm.FConnectionGeneration then Exit;
  FForm.HandleMonitorResult(FSessionAlive, FPingText);
end;

procedure TConnectionMonitorThread.Execute;
var
  Output, LowerOutput, PingOutput: string;
  ExitCode: DWORD;
begin
  // Жива ли сама SoftEther-сессия — тот же признак, что и при установлении
  // соединения (см. TSoftEtherThread.Execute): "Connection Completed" /
  // "Session Established", а не буквальное "Connected"
  FSessionAlive := False;
  if FViaSstp then
  begin
    // rasdial без параметров перечисляет активные подключения Windows —
    // текст вокруг локализован, но имя самого подключения остаётся как есть
    RunProcessCapture('rasdial', 10000, Output, ExitCode);
    FSessionAlive := Pos(LowerCase(SstpConnectionName), LowerCase(Output)) > 0;
  end
  else if FForm.FVpnCmdPath <> '' then
  begin
    RunVpnCmd(FForm.FVpnCmdPath, 'AccountStatusGet ' + SoftEtherAccountName, Output);
    LowerOutput := LowerCase(Output);
    FSessionAlive := (Pos('connection completed', LowerOutput) > 0) or
                      (Pos('session established', LowerOutput) > 0);
  end;

  // Пинг сервера — только для отображения (см. ExtractPingMs); статус сессии
  // выше остаётся единственным, что решает, жива связь или нет
  RunProcessCapture('ping -n 1 -w 1500 ' + FTargetIP, 3000, PingOutput, ExitCode);
  if ExitCode = 0 then
    FPingText := ExtractPingMs(PingOutput)
  else
    FPingText := '-';

  Synchronize(SyncResult);
end;

{ TAppUpdateCheckThread }

constructor TAppUpdateCheckThread.Create(AForm: TForm1; ASilent: Boolean);
begin
  inherited Create(False);
  FreeOnTerminate := True;
  FForm := AForm;
  FSilent := ASilent;
end;

procedure TAppUpdateCheckThread.SyncResult;
begin
  if not FSuccess then
  begin
    if not FSilent then
      ShowMessage('Не удалось проверить обновления программы. Проверьте подключение к интернету.');
    Exit;
  end;

  if CompareVersions(FLatestVersion, AppVersion) > 0 then
  begin
    if MessageDlg('Доступна новая версия программы: ' + FLatestVersion +
         ' (у вас установлена ' + AppVersion + ').' + sLineBreak + sLineBreak +
         'Открыть страницу загрузки на GitHub?',
         mtInformation, [mbYes, mbNo], 0) = mrYes then
      ShellExecute(0, 'open', PChar(FReleaseUrl), nil, nil, SW_SHOWNORMAL);
  end
  else if not FSilent then
    ShowMessage('У вас установлена последняя версия программы (' + AppVersion + ').');
end;

procedure TAppUpdateCheckThread.Execute;
var
  Client: TNetHTTPClient;
  Response: string;
  JSONValue: TJSONValue;
begin
  FSuccess := False;
  Client := TNetHTTPClient.Create(nil);
  try
    try
      // GitHub API требует непустой User-Agent, иначе отвечает 403
      Client.UserAgent := 'MyVPNGate-UpdateCheck';
      Response := Client.Get('https://api.github.com/repos/' + GitHubRepoOwner +
        '/' + GitHubRepoName + '/releases/latest').ContentAsString();

      JSONValue := TJSONObject.ParseJSONValue(Response);
      if Assigned(JSONValue) then
      try
        if JSONValue is TJSONObject then
        begin
          FLatestVersion := TJSONObject(JSONValue).GetValue<string>('tag_name', '');
          FReleaseUrl := TJSONObject(JSONValue).GetValue<string>('html_url', '');
          FSuccess := (FLatestVersion <> '') and (FReleaseUrl <> '');
        end;
      finally
        JSONValue.Free;
      end;
    except
      // Нет сети, репозиторий недоступен, релизов ещё нет и т.п. — тихо
      // считаем, что проверить не удалось, ничего не роняем
      FSuccess := False;
    end;
  finally
    Client.Free;
  end;

  Synchronize(SyncResult);
end;

{ TQRCodeFetchThread }

constructor TQRCodeFetchThread.Create(AForm: TForm1; const AQRText: string);
begin
  inherited Create(False);
  FreeOnTerminate := True;
  FForm := AForm;
  FQRText := AQRText;
end;

procedure TQRCodeFetchThread.SyncResult;
begin
  FForm.ShowServerQRCode(FQRText, FImageBytes, FSuccess);
end;

procedure TQRCodeFetchThread.Execute;
var
  Client: TNetHTTPClient;
  Response: IHTTPResponse;
  Url: string;
  MS: TMemoryStream;
begin
  FSuccess := False;
  Client := TNetHTTPClient.Create(nil);
  try
    try
      Url := 'https://api.qrserver.com/v1/create-qr-code/?size=300x300&data=' +
        TNetEncoding.URL.Encode(FQRText);
      Response := Client.Get(Url);
      if (Response.StatusCode = 200) and Assigned(Response.ContentStream) then
      begin
        // Через ContentStream, а не готовый ContentAsBytes — так надёжнее:
        // это самый базовый способ добраться до тела ответа, доступный
        // независимо от версии Delphi.
        MS := TMemoryStream.Create;
        try
          Response.ContentStream.Position := 0;
          MS.CopyFrom(Response.ContentStream, 0);
          SetLength(FImageBytes, MS.Size);
          if MS.Size > 0 then
            Move(MS.Memory^, FImageBytes[0], MS.Size);
          FSuccess := MS.Size > 0;
        finally
          MS.Free;
        end;
      end;
    except
      // Нет сети, сервис недоступен и т.п. — тихо считаем, что не получилось
      FSuccess := False;
    end;
  finally
    Client.Free;
  end;

  Synchronize(SyncResult);
end;

{ TTCPCheckThread }

constructor TTCPCheckThread.Create(AForm: TForm1; ARowIndex: Integer; AIP: string; APort: Integer; AUdp: Boolean);
begin
  inherited Create(False);
  FreeOnTerminate := True;
  FForm := AForm;
  FRowIndex := ARowIndex;
  FIP := AIP;
  FPort := APort;
  FUdp := AUdp;
end;

// Проверка OpenVPN-сервера по UDP. «Подключиться» к UDP-порту, как к TCP,
// нельзя, поэтому отправляем первый пакет рукопожатия OpenVPN —
// P_CONTROL_HARD_RESET_CLIENT_V2 (опкод 7, key_id 0 → байт $38), случайный
// 8-байтный ID сессии, пустой список подтверждений и packet-id 0, — и ждём
// ответный P_CONTROL_HARD_RESET_SERVER_V2 (опкод 8). В конфигах VPN Gate нет
// tls-auth, так что сервер отвечает на такой пакет без всяких ключей.
function ProbeOpenVpnUdp(const IP: string; Port: Integer): Boolean;
const
  Attempts = 2;           // UDP может потерять пакет — даём второй шанс
  ReplyTimeoutMs = 1500;
var
  UDP: TIdUDPClient;
  Req, Resp: TIdBytes;
  i, Attempt, Len: Integer;
begin
  Result := False;
  UDP := TIdUDPClient.Create(nil);
  try
    UDP.Host := IP;
    UDP.Port := Port;

    SetLength(Req, 14);
    Req[0] := $38;
    for i := 1 to 8 do
      Req[i] := Byte(Random(256)); // ID сессии — любой, лишь бы не нули
    for i := 9 to 13 do
      Req[i] := 0;

    SetLength(Resp, 2048);
    for Attempt := 1 to Attempts do
    begin
      try
        UDP.SendBuffer(Req);
        Len := UDP.ReceiveBuffer(Resp, ReplyTimeoutMs);
        if (Len > 0) and ((Resp[0] shr 3) = 8) then
          Exit(True);
      except
        // ICMP "port unreachable" Windows превращает в ошибку сокета
        // (WSAECONNRESET) — это однозначное «нет», повторять незачем
        Exit(False);
      end;
    end;
  finally
    UDP.Free;
  end;
end;

procedure TTCPCheckThread.UpdateUI;
var
  R: Integer;
begin
  // В FMasterList результат нужно сохранить всегда — иначе он потеряется
  // при следующей перестройке таблицы (например, при смене фильтра)
  FForm.UpdateMasterStatus(FIP, FStatus);

  // Ищем строку в таблице по IP, а не по захваченному раньше FRowIndex — тот
  // мог "уехать", пока проверка шла в фоне (сортировка, смена фильтра)
  for R := 1 to FForm.StringGrid1.RowCount - 1 do
    if Trim(FForm.StringGrid1.Cells[1, R]) = FIP then
    begin
      FForm.StringGrid1.Cells[7, R] := FStatus;
      Break;
    end;

  // Освобождаем место в очереди проверок (см. TForm1.PumpCheckQueue)
  FForm.CheckFinished(FStatus = 'Работает!');
end;

procedure TTCPCheckThread.Execute;
var
  TCPClient: TIdTCPClient;
begin
  if FUdp then
  begin
    if ProbeOpenVpnUdp(FIP, FPort) then
      FStatus := 'Работает!'
    else
      FStatus := 'Недоступен';
    Synchronize(UpdateUI);
    Exit;
  end;

  TCPClient := TIdTCPClient.Create(nil);
  try
    TCPClient.Host := FIP;
    TCPClient.Port := FPort;
    TCPClient.ConnectTimeout := 2000;
    TCPClient.ReadTimeout := 2000;
    try
      TCPClient.Connect;
      FStatus := 'Работает!';
    except
      FStatus := 'Недоступен';
    end;
    try
      if TCPClient.Connected then
        TCPClient.Disconnect;
    except
    end;
  finally
    try
      TCPClient.Free;
    except
      // Известная особенность Indy: после неудачного Connect деструктор
      // TIdTCPClient может сам попытаться разорвать соединение и упасть с
      // EIdNotASocket ("Socket Error #10038 Socket operation on non-socket").
      // Память объекта при этом всё равно освобождается штатно, поэтому
      // просто гасим исключение, чтобы оно не «вылетало» из потока.
    end;
  end;
  Synchronize(UpdateUI);
end;

{ TForm1 }

procedure TForm1.FormCreate(Sender: TObject);
var
  SL, Columns: TStringList;
  i: Integer;
  FilePath: string;
begin
  StringGrid1.ColCount := 8;
  StringGrid1.FixedRows := 1;
  StringGrid1.RowCount := 2;

  // График пинга — в свободном месте верхней панели, справа от фильтров и
  // под кнопками; растягивается вместе с окном. Создаётся в коде, а не в
  // .dfm: это просто поверхность для рисования без своих свойств.
  FPingHistory := TList<Integer>.Create;
  FPingGraph := TPaintBox.Create(Self);
  FPingGraph.Parent := Panel1;
  FPingGraph.SetBounds(480, 58, Panel1.ClientWidth - 480 - 16, Panel1.ClientHeight - 58 - 8);
  FPingGraph.Anchors := [akLeft, akTop, akRight];
  FPingGraph.OnPaint := PingGraphPaint;
  FPingGraph.ShowHint := True; // текст подсказки — в ApplyPingGraphTimer
  Panel1.DoubleBuffered := True; // без этого график мерцает при каждой перерисовке

  // Кнопка быстрого подключения — то же, что пункт «Быстрое подключение» в
  // меню трея, но прямо в окне; её надпись меняется по состоянию (см.
  // UpdateQuickButton). Свободное место — между «Оставить только рабочие» и
  // кнопкой настроек.
  FQuickButton := TButton.Create(Self);
  FQuickButton.Parent := Panel1;
  FQuickButton.SetBounds(Button3.Left + Button3.Width + 10, Button3.Top,
    ButtonSettings.Left - (Button3.Left + Button3.Width) - 20, Button3.Height);
  FQuickButton.Anchors := [akLeft, akTop, akRight]; // сжимается вместе с окном, не наезжая на кнопку настроек
  FQuickButton.OnClick := QuickButtonClick;
  // Иконка-молния — 6-я картинка в ImageList1, в том же стиле, что и у
  // остальных кнопок панели
  FQuickButton.Images := ImageList1;
  FQuickButton.ImageIndex := 5;
  FQuickButton.ImageMargins.Left := 7;
  FQuickButton.Cursor := crHandPoint;
  FQuickButton.Hint := 'Перебирает проверенные рабочие серверы с поддержкой SoftEther ' +
    '(с учётом фильтра по стране и «Только избранное»), от самого быстрого, ' +
    'пока какой-нибудь не подключится';
  FQuickButton.ShowHint := True;
  UpdateQuickButton;

  // Таймер замеров для графика; интервал и адрес задаются в ApplyPingGraphTimer
  // после загрузки настроек
  FPingGraphTimer := TTimer.Create(Self);
  FPingGraphTimer.Enabled := False;
  FPingGraphTimer.OnTimer := PingGraphTimerTick;

  // Сворачивание в трей: значок в трее появляется при сворачивании окна и
  // прячется обратно при восстановлении (см. ApplicationMinimize/RestoreFromTray)
  TrayIcon1.Icon := Application.Icon;
  TrayIcon1.Hint := 'MyVPNGate';
  Application.OnMinimize := ApplicationMinimize;

  // Автообновление списка серверов по таймеру — настройки читаются с диска
  // и сразу применяются к таймеру (кнопка «Настройки» меняет их на лету)
  LoadAutoUpdateSettings;
  ApplyAutoUpdateTimer;
  ApplyPingGraphTimer;

  FOvpnConfigs := TDictionary<string, string>.Create;
  FHostNames := TDictionary<string, string>.Create;
  LoadHostNames;
  FServerProtocols := TDictionary<string, Integer>.Create;
  LoadServerProtocols;
  FContextRow := -1;
  FSortColumn := -1;
  FSortAscending := True;
  FVpnCmdPath := ''; // находим лениво, при первом обращении к SoftEther
  FMasterList := TStringList.Create;
  FShowingWorkingOnly := False;
  FFilterCountry := '';
  FFavoritesOnly := False;
  FConnectedServerIP := '';
  FConnectionGeneration := 0;
  FConsecutiveDrops := 0;
  FCascadeAttemptIPs := nil;
  FCascadeRemaining := 0;
  FCascadeResults := TStringList.Create;
  FCheckQueue := TStringList.Create;
  FRunningChecks := 0;

  // Полоса прогресса и подпись к ней — под кнопками, слева от графика пинга.
  // Общие для «Обновить» (бегущая полоса, пока идёт загрузка) и «Проверить
  // серверы» (сколько проверено из скольких).
  ProgressBar1.SetBounds(16, 60, 160, 16);
  ProgressBar1.Visible := False;
  LblProgress := TLabel.Create(Self);
  LblProgress.Parent := Panel1;
  LblProgress.SetBounds(186, 60, 285, 16);
  LblProgress.AutoSize := False;
  LblProgress.Caption := '';

  LoadFavorites;

  // Удалённые пользователем серверы — тот же принцип, что у избранного
  FRemovedServers := TStringList.Create;
  FRemovedServers.Sorted := True;
  FRemovedServers.Duplicates := dupIgnore;
  try
    if FileExists(ExtractFilePath(ParamStr(0)) + RemovedServersFile) then
      FRemovedServers.LoadFromFile(ExtractFilePath(ParamStr(0)) + RemovedServersFile);
  except
  end;

  // Пункт «Удалить сервер» — в конец контекстного меню таблицы
  MenuRemoveServer := TMenuItem.Create(PopupMenu1);
  MenuRemoveServer.Caption := 'Удалить сервер (больше не показывать)';
  MenuRemoveServer.OnClick := MenuRemoveServerClick;
  PopupMenu1.Items.Add(NewLine);
  PopupMenu1.Items.Add(MenuRemoveServer);

  // Заголовки колонок
  StringGrid1.Cells[0, 0] := '№';
  UpdateSortHeaders; // задаёт IP/Порт/Страна/Пинг/Скорость (колонки 1-5, сортируемые кликом по шапке)
  StringGrid1.Cells[6, 0] := 'Протокол';
  StringGrid1.Cells[7, 0] := 'Статус';

  // Ширина колонок
  StringGrid1.ColWidths[0] := 40;
  StringGrid1.ColWidths[1] := 130;
  StringGrid1.ColWidths[2] := 60;
  StringGrid1.ColWidths[3] := 100;
  StringGrid1.ColWidths[4] := 85;
  StringGrid1.ColWidths[5] := 130;
  StringGrid1.ColWidths[6] := 170; // транспорт OpenVPN + какие ещё протоколы есть у сервера
  StringGrid1.ColWidths[7] := 150;

  StringGrid1.DoubleBuffered := True;
  StringGrid1.Options := StringGrid1.Options + [goRowSelect];
  StringGrid1.Options := StringGrid1.Options - [goEditing];
  // PopupMenu1 намеренно НЕ назначается через StringGrid1.PopupMenu — меню
  // показывается вручную из StringGrid1MouseDown (см. там), чтобы не зависеть
  // от WM_CONTEXTMENU/OnContextPopup и не показать его дважды.

  SaveDialog1.DefaultExt := 'ovpn';
  SaveDialog1.Filter := 'Конфигурация OpenVPN (*.ovpn)|*.ovpn|Все файлы (*.*)|*.*';

  OpenDialog1.Filter := 'vpncmd.exe|vpncmd.exe|Все файлы (*.*)|*.*';
  OpenDialog1.Title := 'Укажите путь к vpncmd.exe (SoftEther VPN Client)';

  // Дата/время последнего успешного обновления списка серверов — сохраняется
  // отдельным файлом, потому что servers.txt на диске может быть старым
  // (загружен в прошлый раз), и без этой отметки не видно, насколько
  // актуален список
  if StatusBar1.Panels.Count > 3 then
  try
    if FileExists(ExtractFilePath(ParamStr(0)) + ServersUpdatedFile) then
      StatusBar1.Panels[3].Text := 'Обновлено: ' +
        Trim(TFile.ReadAllText(ExtractFilePath(ParamStr(0)) + ServersUpdatedFile))
    else
      StatusBar1.Panels[3].Text := 'Обновлено: —';
  except
    StatusBar1.Panels[3].Text := 'Обновлено: —';
  end;

  // Всё содержимое servers.txt читается прямо в FMasterList (тот же формат
  // из 7 полей, что и внутри самого списка) — сама таблица заполняется уже
  // из него через RebuildGridFromMaster, с учётом текущих фильтров/сортировки
  FilePath := ExtractFilePath(ParamStr(0)) + 'servers.txt';
  if FileExists(FilePath) then
  begin
    SL := TStringList.Create;
    Columns := TStringList.Create;
    Columns.StrictDelimiter := True;
    Columns.Delimiter := ',';
    try
      SL.LoadFromFile(FilePath);
      for i := 0 to SL.Count - 1 do
      begin
        if Trim(SL[i]) = '' then Continue;
        Columns.DelimitedText := SL[i];
        if (Columns.Count >= 7) and not IsRemovedServer(Columns[0]) then
          FMasterList.Add(SL[i]);
      end;
    finally
      SL.Free;
      Columns.Free;
    end;
  end;

  PopulateCountryCombo;
  RebuildGridFromMaster; // сама вызывает UpdateSortHeaders/UpdateStats

  // Запуск по автозагрузке Windows (см. SetAutoStartEnabled) сразу сворачивает
  // окно в трей, не показывая его на экране
  if FindCmdLineSwitch('minimized') then
  begin
    Hide;
    TrayIcon1.Visible := True;
  end;

  // Тихая проверка обновлений самой программы — ничего не покажет, если
  // обновлений нет или сеть недоступна (см. TAppUpdateCheckThread); вручную
  // её же можно вызвать пунктом «Проверить обновления программы» в трее
  TAppUpdateCheckThread.Create(Self, True);
end;

procedure TForm1.FormDestroy(Sender: TObject);
begin
  FPingGraphTimer.Enabled := False;
  FPingHistory.Free;
  FOvpnConfigs.Free;
  FHostNames.Free;
  FServerProtocols.Free;
  FMasterList.Free;
  FFavorites.Free;
  FRemovedServers.Free;
  FSkipCountries.Free;
  FCascadeAttemptIPs.Free;
  FCascadeResults.Free;
  FCheckQueue.Free;
end;

// Application.OnMinimize срабатывает при сворачивании главного окна —
// прячем его с панели задач и показываем значок в трее вместо него
procedure TForm1.ApplicationMinimize(Sender: TObject);
begin
  Hide;
  TrayIcon1.Visible := True;
end;

// Возвращает окно из трея обратно на экран (по двойному клику на значке
// или пункту «Показать» его контекстного меню)
procedure TForm1.RestoreFromTray;
begin
  TrayIcon1.Visible := False;
  Show;
  WindowState := wsNormal;
  Application.BringToFront;
end;

procedure TForm1.TrayIcon1DblClick(Sender: TObject);
begin
  RestoreFromTray;
end;

procedure TForm1.MenuTrayShowClick(Sender: TObject);
begin
  RestoreFromTray;
end;

procedure TForm1.MenuTrayExitClick(Sender: TObject);
begin
  Close;
end;

procedure TForm1.FormResize(Sender: TObject);
var
  TotalWidth: Integer;
begin
  if Assigned(StringGrid1) and (StringGrid1.ColCount = 8) then
  begin
    TotalWidth := StringGrid1.ClientWidth - StringGrid1.ColWidths[0] -
                  StringGrid1.ColWidths[1] - StringGrid1.ColWidths[2] -
                  StringGrid1.ColWidths[3] - StringGrid1.ColWidths[4] -
                  StringGrid1.ColWidths[5] - StringGrid1.ColWidths[6] - 20;
    if TotalWidth > 150 then
      StringGrid1.ColWidths[7] := TotalWidth;
  end;

  // Панель статуса VPN (2) забирает всё свободное место: при фиксированных
  // 300 пикселях текст ошибки обрезался на полуслове, и было не понять, что
  // произошло. Остальные панели — фиксированной ширины.
  if Assigned(StatusBar1) and (StatusBar1.Panels.Count > 3) then
  begin
    TotalWidth := StatusBar1.ClientWidth - StatusBar1.Panels[0].Width -
                  StatusBar1.Panels[1].Width - StatusBar1.Panels[3].Width - 20;
    if TotalWidth > 300 then
      StatusBar1.Panels[2].Width := TotalWidth;
  end;
end;

procedure TForm1.Button1Click(Sender: TObject);
begin
  StartServerListUpdate(False);
end;

// Общий запуск фоновой загрузки списка — как по нажатию «Обновить» вручную,
// так и по таймеру автообновления (AIsAuto = True)
procedure TForm1.StartServerListUpdate(AIsAuto: Boolean);
begin
  // Сброс фильтра «Оставить только рабочие» откладываем до момента, когда
  // список действительно успешно загрузится (см. TUpdateThread.UpdateUI) —
  // если здесь сбросить его заранее, а загрузка не удастся (нет сети и т.п.),
  // отложенный фильтром полный список будет потерян, а в таблице так и
  // останутся только отфильтрованные строки, как будто остальные исчезли.

  // Кнопка остаётся на месте, но недоступна (исключает повторные нажатия);
  // под кнопками — бегущая полоса и подпись, что происходит. Раньше полоса
  // появлялась вместо самой кнопки, и было непонятно, что это и долго ли ждать.
  Button1.Enabled := False;
  ProgressBar1.Style := pbstMarquee;
  ProgressBar1.Visible := True;
  LblProgress.Caption := 'Загрузка списка серверов с vpngate.net...';

  // Запускаем фоновую загрузку
  TUpdateThread.Create(Self, AIsAuto);
end;

// Срабатывает по таймеру автообновления (интервал задаётся в «Настройках»)
procedure TForm1.UpdateTimerTimer(Sender: TObject);
begin
  // Если обновление уже идёт (например, только что нажали «Обновить»
  // вручную) — пропускаем это срабатывание, следующее будет через интервал
  if not Button1.Enabled then Exit;
  StartServerListUpdate(True);
end;

// Читает настройки автообновления из autoupdate.ini рядом с исполняемым
// файлом; если файла ещё нет (первый запуск) — используются значения по
// умолчанию (автообновление выключено)
procedure TForm1.LoadAutoUpdateSettings;
var
  Ini: TIniFile;
begin
  FAutoUpdateEnabled := False;
  FAutoUpdateMinutes := DefaultAutoUpdateMinutes;
  FAutoReconnectEnabled := False;
  FPingGraphHost := DefaultPingGraphHost;
  FPingGraphSeconds := DefaultPingGraphSeconds;
  FKeepServersHours := DefaultKeepServersHours;
  if not Assigned(FSkipCountries) then
  begin
    FSkipCountries := TStringList.Create;
    FSkipCountries.Sorted := True;
    FSkipCountries.Duplicates := dupIgnore;
    FSkipCountries.CaseSensitive := False;
  end;
  FSkipCountries.Clear;
  try
    Ini := TIniFile.Create(ExtractFilePath(ParamStr(0)) + AutoUpdateSettingsFile);
    try
      FAutoUpdateEnabled := Ini.ReadBool('AutoUpdate', 'Enabled', False);
      FAutoUpdateMinutes := Ini.ReadInteger('AutoUpdate', 'Minutes', DefaultAutoUpdateMinutes);
      FAutoReconnectEnabled := Ini.ReadBool('Connection', 'AutoReconnect', False);
      FPingGraphHost := Trim(Ini.ReadString('PingGraph', 'Host', DefaultPingGraphHost));
      FPingGraphSeconds := Ini.ReadInteger('PingGraph', 'Seconds', DefaultPingGraphSeconds);
      FKeepServersHours := Ini.ReadInteger('Servers', 'KeepHours', DefaultKeepServersHours);
      // Страны через '|' — в названиях встречаются пробелы и запятые нет
      FSkipCountries.AddStrings(Ini.ReadString('QuickConnect', 'SkipCountries', '').Split(['|'],
        TStringSplitOptions.ExcludeEmpty));
    finally
      Ini.Free;
    end;
  except
    // Файла может не быть или он повреждён — остаёмся со значениями по умолчанию
  end;

  if FAutoUpdateMinutes < MinAutoUpdateMinutes then FAutoUpdateMinutes := MinAutoUpdateMinutes;
  if FAutoUpdateMinutes > MaxAutoUpdateMinutes then FAutoUpdateMinutes := MaxAutoUpdateMinutes;
  if FPingGraphHost = '' then FPingGraphHost := DefaultPingGraphHost;
  if FPingGraphSeconds < MinPingGraphSeconds then FPingGraphSeconds := MinPingGraphSeconds;
  if FPingGraphSeconds > MaxPingGraphSeconds then FPingGraphSeconds := MaxPingGraphSeconds;
  if FKeepServersHours < 0 then FKeepServersHours := 0;
  if FKeepServersHours > MaxKeepServersHours then FKeepServersHours := MaxKeepServersHours;
end;

procedure TForm1.SaveAutoUpdateSettings;
var
  Ini: TIniFile;
begin
  try
    Ini := TIniFile.Create(ExtractFilePath(ParamStr(0)) + AutoUpdateSettingsFile);
    try
      Ini.WriteBool('AutoUpdate', 'Enabled', FAutoUpdateEnabled);
      Ini.WriteInteger('AutoUpdate', 'Minutes', FAutoUpdateMinutes);
      Ini.WriteBool('Connection', 'AutoReconnect', FAutoReconnectEnabled);
      Ini.WriteString('PingGraph', 'Host', FPingGraphHost);
      Ini.WriteInteger('PingGraph', 'Seconds', FPingGraphSeconds);
      Ini.WriteInteger('Servers', 'KeepHours', FKeepServersHours);
      Ini.WriteString('QuickConnect', 'SkipCountries', string.Join('|', FSkipCountries.ToStringArray));
    finally
      Ini.Free;
    end;
  except
    // Не критично, если не удалось сохранить настройки на диск
  end;
end;

// Применяет FAutoUpdateEnabled/FAutoUpdateMinutes к самому таймеру
procedure TForm1.ApplyAutoUpdateTimer;
begin
  UpdateTimer.Interval := FAutoUpdateMinutes * 60000;
  UpdateTimer.Enabled := FAutoUpdateEnabled;
end;

// Небольшой модальный диалог настроек — собирается прямо в коде, без
// отдельной формы, чтобы не плодить лишние файлы .pas/.dfm ради двух полей
procedure TForm1.ShowAutoUpdateSettingsDialog;
var
  Dlg: TForm;
  ChkEnabled, ChkAutoStart, ChkAutoReconnect: TCheckBox;
  LblMinutes, LblPingHost, LblPingSeconds, LblKeepHours: TLabel;
  EditMinutes, EditPingHost, EditPingSeconds, EditKeepHours: TEdit;
  BtnOK, BtnCancel, BtnRestore: TButton;
  Minutes, PingSeconds, KeepHours, i: Integer;
  LblSkip, LblKeepHint: TLabel;
  ListSkip: TCheckListBox;
  Countries: TStringList;
  Cols: TArray<string>;
begin
  Dlg := TForm.Create(Self);
  try
    Dlg.Caption := 'Настройки';
    Dlg.BorderStyle := bsDialog;
    Dlg.Position := poOwnerFormCenter;
    Dlg.Font := Self.Font;
    Dlg.ClientWidth := 640;
    Dlg.ClientHeight := 356;

    ChkEnabled := TCheckBox.Create(Dlg);
    ChkEnabled.Parent := Dlg;
    ChkEnabled.SetBounds(16, 16, 360, 20);
    ChkEnabled.Caption := 'Автоматически обновлять список серверов';
    ChkEnabled.Checked := FAutoUpdateEnabled;

    LblMinutes := TLabel.Create(Dlg);
    LblMinutes.Parent := Dlg;
    LblMinutes.SetBounds(16, 52, 320, 16);
    LblMinutes.Caption := Format('Интервал, минут (от %d до %d):',
      [MinAutoUpdateMinutes, MaxAutoUpdateMinutes]);

    EditMinutes := TEdit.Create(Dlg);
    EditMinutes.Parent := Dlg;
    EditMinutes.SetBounds(16, 72, 80, 23);
    EditMinutes.NumbersOnly := True;
    EditMinutes.MaxLength := 5;
    EditMinutes.Text := IntToStr(FAutoUpdateMinutes);

    ChkAutoStart := TCheckBox.Create(Dlg);
    ChkAutoStart.Parent := Dlg;
    ChkAutoStart.SetBounds(16, 108, 360, 20);
    ChkAutoStart.Caption := 'Запускать вместе с Windows (свёрнуто в трей)';
    ChkAutoStart.Checked := IsAutoStartEnabled;

    ChkAutoReconnect := TCheckBox.Create(Dlg);
    ChkAutoReconnect.Parent := Dlg;
    ChkAutoReconnect.SetBounds(16, 144, 360, 20);
    ChkAutoReconnect.Caption := 'Переподключаться к другому серверу при обрыве связи';
    ChkAutoReconnect.Checked := FAutoReconnectEnabled;

    // График пинга: что пинговать без VPN и как часто
    LblPingHost := TLabel.Create(Dlg);
    LblPingHost.Parent := Dlg;
    LblPingHost.SetBounds(16, 180, 200, 16);
    LblPingHost.Caption := 'График пинга без VPN — адрес:';

    EditPingHost := TEdit.Create(Dlg);
    EditPingHost.Parent := Dlg;
    EditPingHost.SetBounds(16, 200, 200, 23);
    EditPingHost.MaxLength := 253;
    EditPingHost.Text := FPingGraphHost;

    LblPingSeconds := TLabel.Create(Dlg);
    LblPingSeconds.Parent := Dlg;
    LblPingSeconds.SetBounds(232, 180, 120, 16);
    LblPingSeconds.Caption := Format('Раз в, сек (%d–%d):', [MinPingGraphSeconds, MaxPingGraphSeconds]);

    EditPingSeconds := TEdit.Create(Dlg);
    EditPingSeconds.Parent := Dlg;
    EditPingSeconds.SetBounds(232, 200, 60, 23);
    EditPingSeconds.NumbersOnly := True;
    EditPingSeconds.MaxLength := 2;
    EditPingSeconds.Text := IntToStr(FPingGraphSeconds);

    // Накопление серверов из разных обновлений
    LblKeepHours := TLabel.Create(Dlg);
    LblKeepHours.Parent := Dlg;
    LblKeepHours.SetBounds(16, 236, 360, 16);
    LblKeepHours.Caption := 'Хранить серверы из прошлых обновлений, часов:';

    EditKeepHours := TEdit.Create(Dlg);
    EditKeepHours.Parent := Dlg;
    EditKeepHours.SetBounds(16, 256, 60, 23);
    EditKeepHours.NumbersOnly := True;
    EditKeepHours.MaxLength := 3;
    EditKeepHours.Text := IntToStr(FKeepServersHours);

    LblKeepHint := TLabel.Create(Dlg);
    LblKeepHint.Parent := Dlg;
    LblKeepHint.SetBounds(86, 260, 290, 16);
    LblKeepHint.Caption := Format('0 — не хранить, максимум %d (неделя)', [MaxKeepServersHours]);

    // Страны, которые «Быстрое подключение» пропускает: все страны из
    // текущего списка плюс уже отмеченные (даже если их серверов сейчас нет)
    LblSkip := TLabel.Create(Dlg);
    LblSkip.Parent := Dlg;
    LblSkip.SetBounds(392, 16, 232, 16);
    LblSkip.AutoSize := False;
    LblSkip.Caption := 'Пропускать при быстром подключении:';
    LblSkip.Hint := 'Отмеченные страны не выбираются «Быстрым подключением» и автопереподключением';
    LblSkip.ShowHint := True;

    ListSkip := TCheckListBox.Create(Dlg);
    ListSkip.Parent := Dlg;
    ListSkip.SetBounds(392, 40, 232, Dlg.ClientHeight - 40 - 56);
    ListSkip.ScrollWidth := 340; // длинные названия вроде "Croatia (LOCAL Name: Hrvatska)"
    Countries := TStringList.Create;
    try
      Countries.Sorted := True;
      Countries.Duplicates := dupIgnore;
      for i := 0 to FMasterList.Count - 1 do
      begin
        Cols := FMasterList[i].Split([',']);
        if (Length(Cols) >= 7) and (Trim(Cols[2]) <> '') then
          Countries.Add(Cols[2]);
      end;
      Countries.AddStrings(FSkipCountries);
      ListSkip.Items.Assign(Countries);
    finally
      Countries.Free;
    end;
    for i := 0 to ListSkip.Items.Count - 1 do
      ListSkip.Checked[i] := FSkipCountries.IndexOf(ListSkip.Items[i]) >= 0;

    // Удалённые серверы (см. MenuRemoveServerClick) — вернуть их можно отсюда
    BtnRestore := TButton.Create(Dlg);
    BtnRestore.Parent := Dlg;
    BtnRestore.SetBounds(16, Dlg.ClientHeight - 40, 160, 28);
    if FRemovedServers.Count > 0 then
      BtnRestore.Caption := Format('Вернуть удалённые (%d)', [FRemovedServers.Count])
    else
    begin
      BtnRestore.Caption := 'Удалённых серверов нет';
      BtnRestore.Enabled := False;
    end;
    BtnRestore.OnClick := RestoreRemovedServersClick;

    BtnOK := TButton.Create(Dlg);
    BtnOK.Parent := Dlg;
    BtnOK.Caption := 'ОК';
    BtnOK.ModalResult := mrOk;
    BtnOK.Default := True;
    BtnOK.SetBounds(Dlg.ClientWidth - 176, Dlg.ClientHeight - 40, 80, 28);

    BtnCancel := TButton.Create(Dlg);
    BtnCancel.Parent := Dlg;
    BtnCancel.Caption := 'Отмена';
    BtnCancel.ModalResult := mrCancel;
    BtnCancel.Cancel := True;
    BtnCancel.SetBounds(Dlg.ClientWidth - 88, Dlg.ClientHeight - 40, 72, 28);

    Dlg.ActiveControl := ChkEnabled;

    if Dlg.ShowModal = mrOk then
    begin
      Minutes := StrToIntDef(Trim(EditMinutes.Text), FAutoUpdateMinutes);
      if Minutes < MinAutoUpdateMinutes then Minutes := MinAutoUpdateMinutes;
      if Minutes > MaxAutoUpdateMinutes then Minutes := MaxAutoUpdateMinutes;

      FAutoUpdateEnabled := ChkEnabled.Checked;
      FAutoUpdateMinutes := Minutes;
      FAutoReconnectEnabled := ChkAutoReconnect.Checked;

      PingSeconds := StrToIntDef(Trim(EditPingSeconds.Text), FPingGraphSeconds);
      if PingSeconds < MinPingGraphSeconds then PingSeconds := MinPingGraphSeconds;
      if PingSeconds > MaxPingGraphSeconds then PingSeconds := MaxPingGraphSeconds;
      FPingGraphSeconds := PingSeconds;
      // Пробелы и прочее, что ping.exe воспринял бы как лишние параметры, не пускаем
      if (Trim(EditPingHost.Text) <> '') and (Pos(' ', Trim(EditPingHost.Text)) = 0) then
        FPingGraphHost := Trim(EditPingHost.Text);

      KeepHours := StrToIntDef(Trim(EditKeepHours.Text), FKeepServersHours);
      if KeepHours < 0 then KeepHours := 0;
      if KeepHours > MaxKeepServersHours then KeepHours := MaxKeepServersHours;
      FKeepServersHours := KeepHours;

      FSkipCountries.Clear;
      for i := 0 to ListSkip.Items.Count - 1 do
        if ListSkip.Checked[i] then
          FSkipCountries.Add(ListSkip.Items[i]);

      SaveAutoUpdateSettings;
      ApplyAutoUpdateTimer;
      ApplyPingGraphTimer;

      SetAutoStartEnabled(ChkAutoStart.Checked);
    end;
  finally
    Dlg.Free;
  end;
end;

procedure TForm1.ButtonSettingsClick(Sender: TObject);
begin
  ShowAutoUpdateSettingsDialog;
end;

// Запускает проверку доступности сервера из строки таблицы. У серверов с
// протоколом UDP в колонке «Порт» стоит UDP-порт OpenVPN: TCP-коннект на
// него не проходит никогда, и раньше такие серверы всегда получали
// «Недоступен» и прятались фильтром «Оставить только рабочие». Их
// проверяем UDP-пакетом OpenVPN (см. ProbeOpenVpnUdp).
//
// Проверки идут через очередь, не больше MaxParallelChecks одновременно:
// при накопленном списке в 1000+ серверов «Проверить серверы» иначе разом
// запустил бы 1000 потоков и столько же сетевых соединений.
procedure TForm1.StartCheckForRow(ARow: Integer);
var
  Job: string;
begin
  // «В очереди» — ещё ждёт; «Проверка...» — проверяется прямо сейчас (см. PumpCheckQueue)
  StringGrid1.Cells[7, ARow] := 'В очереди';
  Job := Trim(StringGrid1.Cells[1, ARow]) + '|' + IntToStr(StrToIntDef(StringGrid1.Cells[2, ARow], 443));
  if SameText(Trim(StringGrid1.Cells[6, ARow]), 'UDP') then
    Job := Job + '|U';
  FCheckQueue.Add(Job);
  Inc(FCheckTotal);
  PumpCheckQueue;
  UpdateCheckProgress;
end;

procedure TForm1.PumpCheckQueue;
var
  Parts: TArray<string>;
  R: Integer;
begin
  while (FRunningChecks < MaxParallelChecks) and (FCheckQueue.Count > 0) do
  begin
    Parts := FCheckQueue[0].Split(['|']);
    FCheckQueue.Delete(0);
    Inc(FRunningChecks);
    // Отмечаем в таблице, какие серверы проверяются именно сейчас
    for R := 1 to StringGrid1.RowCount - 1 do
      if Trim(StringGrid1.Cells[1, R]) = Parts[0] then
      begin
        StringGrid1.Cells[7, R] := 'Проверка...';
        Break;
      end;
    TTCPCheckThread.Create(Self, -1, Parts[0], StrToIntDef(Parts[1], 443),
      (Length(Parts) > 2) and (Parts[2] = 'U'));
  end;
end;

procedure TForm1.CheckFinished(Working: Boolean);
begin
  if FRunningChecks > 0 then
    Dec(FRunningChecks);
  if FCheckDone < FCheckTotal then
  begin
    Inc(FCheckDone);
    if Working then Inc(FCheckWorking);
  end;
  PumpCheckQueue;
  UpdateCheckProgress;
end;

// Полоса прогресса и подпись для текущей серии проверок; по окончании —
// итог. Пока идёт загрузка списка («Обновить»), полоса занята ею.
procedure TForm1.UpdateCheckProgress;
begin
  if FCheckTotal = 0 then Exit;
  if FCheckDone < FCheckTotal then
  begin
    if Button1.Enabled then
    begin
      ProgressBar1.Style := pbstNormal;
      ProgressBar1.Max := FCheckTotal;
      ProgressBar1.Position := FCheckDone;
      ProgressBar1.Visible := True;
      // Какие именно серверы проверяются сейчас — видно в таблице («Проверка...»)
      LblProgress.Caption := Format('Проверено %d из %d, рабочих %d',
        [FCheckDone, FCheckTotal, FCheckWorking]);
    end;
    Button2.Caption := 'Остановить проверку';
  end
  else
  begin
    if Button1.Enabled then
      ProgressBar1.Visible := False;
    LblProgress.Caption := Format('Проверка завершена: рабочих %d из %d', [FCheckWorking, FCheckTotal]);
    Button2.Caption := 'Проверить серверы';
    FCheckTotal := 0;
    FCheckDone := 0;
    FCheckWorking := 0;
  end;
end;

// Останавливает серию проверок: ещё не начатые убираются из очереди (их
// статус в таблице возвращается к прежнему), уже идущие доработают сами
procedure TForm1.StopChecks;
var
  i, R: Integer;
  IP: string;
  Cols: TArray<string>;
begin
  for i := 0 to FCheckQueue.Count - 1 do
  begin
    IP := FCheckQueue[i].Split(['|'])[0];
    for R := 1 to StringGrid1.RowCount - 1 do
      if Trim(StringGrid1.Cells[1, R]) = IP then
      begin
        StringGrid1.Cells[7, R] := 'Ожидание';
        Break;
      end;
  end;
  // Прежний статус — из FMasterList (там «В очереди» не записывается)
  for R := 1 to StringGrid1.RowCount - 1 do
    if StringGrid1.Cells[7, R] = 'Ожидание' then
      for i := 0 to FMasterList.Count - 1 do
      begin
        Cols := FMasterList[i].Split([',']);
        if (Length(Cols) >= 7) and (Cols[0] = Trim(StringGrid1.Cells[1, R])) then
        begin
          StringGrid1.Cells[7, R] := Cols[6];
          Break;
        end;
      end;
  FCheckQueue.Clear;
  // Остаток серии — только уже запущенные проверки
  FCheckTotal := FCheckDone + FRunningChecks;
  UpdateCheckProgress;
end;

// Объединяет свежую выдачу VPN Gate с уже накопленным списком. Каждая строка
// FMasterList — 7 полей + 8-е: время (Unix), когда сервер последний раз был в
// выдаче. Свежие серверы получают текущее время; если сервер уже был в
// списке, его статус проверки сохраняется. Серверы, которых в выдаче нет
// дольше FKeepServersHours часов, удаляются (волонтёрские узлы часто меняют
// IP и исчезают навсегда). FKeepServersHours = 0 — прежнее поведение: в
// списке только свежая выдача.
procedure TForm1.MergeFreshServers(Fresh: TStrings);
var
  NowUnix, SeenUnix: Int64;
  OldByIP: TDictionary<string, string>;
  FreshIPs: TDictionary<string, Boolean>;
  Merged: TStringList;
  Cols, OldCols: TArray<string>;
  i: Integer;
  OldLine: string;
begin
  NowUnix := DateTimeToUnix(Now);
  OldByIP := TDictionary<string, string>.Create;
  FreshIPs := TDictionary<string, Boolean>.Create;
  Merged := TStringList.Create;
  try
    for i := 0 to FMasterList.Count - 1 do
    begin
      Cols := FMasterList[i].Split([',']);
      if Length(Cols) >= 7 then
        OldByIP.AddOrSetValue(Cols[0], FMasterList[i]);
    end;

    for i := 0 to Fresh.Count - 1 do
    begin
      Cols := Fresh[i].Split([',']);
      if (Length(Cols) < 7) or FreshIPs.ContainsKey(Cols[0]) then Continue;
      if IsRemovedServer(Cols[0]) then Continue; // удалён пользователем — даже если снова пришёл в выдаче
      FreshIPs.Add(Cols[0], True);
      // Статус проверки сохраняем от прежней записи — иначе после каждого
      // обновления пришлось бы заново проверять весь накопленный список
      if OldByIP.TryGetValue(Cols[0], OldLine) then
      begin
        OldCols := OldLine.Split([',']);
        Cols[6] := OldCols[6];
      end;
      Merged.Add(string.Join(',', Copy(Cols, 0, 7)) + ',' + IntToStr(NowUnix));
    end;

    if FKeepServersHours > 0 then
      for i := 0 to FMasterList.Count - 1 do
      begin
        Cols := FMasterList[i].Split([',']);
        if (Length(Cols) < 7) or FreshIPs.ContainsKey(Cols[0]) then Continue;
        if Length(Cols) >= 8 then
          SeenUnix := StrToInt64Def(Cols[7], NowUnix)
        else
          SeenUnix := NowUnix; // запись из старой версии без отметки — считаем только что виденной
        if NowUnix - SeenUnix <= Int64(FKeepServersHours) * 3600 then
          Merged.Add(string.Join(',', Copy(Cols, 0, 7)) + ',' + IntToStr(SeenUnix));
      end;

    FMasterList.Assign(Merged);
  finally
    Merged.Free;
    FreshIPs.Free;
    OldByIP.Free;
  end;
end;

// Во время проверки та же кнопка останавливает её
procedure TForm1.Button2Click(Sender: TObject);
var
  i: Integer;
begin
  if FCheckDone < FCheckTotal then
  begin
    StopChecks;
    Exit;
  end;
  for i := 1 to StringGrid1.RowCount - 1 do
  begin
    if Trim(StringGrid1.Cells[1, i]) <> '' then
      StartCheckForRow(i);
  end;
end;

// «Оставить только рабочие» — просто переключатель одного из фильтров;
// сама перерисовка (и то, что скрытые серверы не теряются, а лишь не
// показываются) обеспечивается тем, что RebuildGridFromMaster всегда
// строит таблицу заново из FMasterList, который этот фильтр не трогает.
procedure TForm1.Button3Click(Sender: TObject);
begin
  FShowingWorkingOnly := not FShowingWorkingOnly;
  if FShowingWorkingOnly then
    Button3.Caption := 'Показать все серверы'
  else
    Button3.Caption := 'Оставить только рабочие';
  RebuildGridFromMaster;
end;

// Перестраивает StringGrid1 из FMasterList — единственное место, где
// таблица заполняется данными. Применяет все активные фильтры (только
// рабочие / страна / только избранное) и сохраняет текущую сортировку.
procedure TForm1.RebuildGridFromMaster;
var
  i, RIdx: Integer;
  Cols: TArray<string>;
  IP, Status, Country: string;
  Keep: Boolean;
begin
  RIdx := 0;

  if FMasterList.Count > 0 then
  begin
    StringGrid1.RowCount := FMasterList.Count + 1;
    for i := 0 to FMasterList.Count - 1 do
    begin
      Cols := FMasterList[i].Split([',']);
      if Length(Cols) < 7 then Continue;

      IP := Cols[0];
      Country := Cols[2];
      Status := Cols[6];

      Keep := True;
      if FShowingWorkingOnly and (Status <> 'Работает!') then Keep := False;
      if Keep and (FFilterCountry <> '') and (Country <> FFilterCountry) then Keep := False;
      if Keep and FFavoritesOnly and (not IsFavorite(IP)) then Keep := False;
      if not Keep then Continue;

      Inc(RIdx);
      StringGrid1.Cells[0, RIdx] := IntToStr(RIdx);
      StringGrid1.Cells[1, RIdx] := Cols[0];
      StringGrid1.Cells[2, RIdx] := Cols[1];
      StringGrid1.Cells[3, RIdx] := Cols[2];
      StringGrid1.Cells[4, RIdx] := Cols[3];
      StringGrid1.Cells[5, RIdx] := Cols[4];
      StringGrid1.Cells[6, RIdx] := Cols[5];
      StringGrid1.Cells[7, RIdx] := Cols[6];
    end;
  end;

  if RIdx > 0 then
    StringGrid1.RowCount := RIdx + 1
  else
  begin
    StringGrid1.RowCount := 2;
    for i := 0 to 7 do
      StringGrid1.Cells[i, 1] := '';
  end;

  ApplySort;
  UpdateSortHeaders;
  UpdateStats;
end;

// Обновляет поле "Статус" (последнее из 7) в FMasterList для сервера с
// данным IP. Вызывается после проверки (единичной или массовой), чтобы
// результат не потерялся при следующей перестройке таблицы — например,
// при смене фильтра.
procedure TForm1.UpdateMasterStatus(const IP, NewStatus: string);
var
  i: Integer;
  Cols: TArray<string>;
begin
  for i := 0 to FMasterList.Count - 1 do
  begin
    Cols := FMasterList[i].Split([',']);
    if (Length(Cols) >= 7) and (Cols[0] = IP) then
    begin
      FMasterList[i] := Cols[0] + ',' + Cols[1] + ',' + Cols[2] + ',' +
        Cols[3] + ',' + Cols[4] + ',' + Cols[5] + ',' + NewStatus;
      // 8-е поле — когда сервер последний раз был в выдаче VPN Gate (см. MergeFreshServers)
      if Length(Cols) >= 8 then
        FMasterList[i] := FMasterList[i] + ',' + Cols[7];
      Break;
    end;
  end;
end;

// Заполняет ComboCountry уникальными странами из FMasterList (плюс пункт
// "Все страны" сверху). Вызывается после каждой загрузки списка. Если
// страна, на которую был установлен фильтр, больше не встречается —
// сбрасывает его, а не оставляет таблицу молча пустой.
procedure TForm1.PopulateCountryCombo;
var
  i, Idx: Integer;
  Cols: TArray<string>;
  Countries: TStringList;
  PrevSelected: string;
begin
  PrevSelected := FFilterCountry;

  Countries := TStringList.Create;
  try
    Countries.Sorted := True;
    Countries.Duplicates := dupIgnore;
    for i := 0 to FMasterList.Count - 1 do
    begin
      Cols := FMasterList[i].Split([',']);
      if (Length(Cols) >= 7) and (Trim(Cols[2]) <> '') then
        Countries.Add(Cols[2]);
    end;

    ComboCountry.Items.BeginUpdate;
    try
      ComboCountry.Items.Clear;
      ComboCountry.Items.Add(AllCountriesLabel);
      ComboCountry.Items.AddStrings(Countries);
    finally
      ComboCountry.Items.EndUpdate;
    end;
  finally
    Countries.Free;
  end;

  if PrevSelected <> '' then
  begin
    Idx := ComboCountry.Items.IndexOf(PrevSelected);
    if Idx >= 0 then
      ComboCountry.ItemIndex := Idx
    else
    begin
      FFilterCountry := '';
      ComboCountry.ItemIndex := 0;
    end;
  end
  else
    ComboCountry.ItemIndex := 0;
end;

procedure TForm1.ComboCountryChange(Sender: TObject);
begin
  if ComboCountry.ItemIndex <= 0 then
    FFilterCountry := ''
  else
    FFilterCountry := ComboCountry.Items[ComboCountry.ItemIndex];
  RebuildGridFromMaster;
end;

procedure TForm1.ChkFavoritesOnlyClick(Sender: TObject);
begin
  FFavoritesOnly := ChkFavoritesOnly.Checked;
  RebuildGridFromMaster;
end;

// Читает favorites.txt (по одному IP в строке) рядом с исполняемым файлом.
// Список избранного не зависит от FMasterList и переживает обновления —
// сверяется по IP, а не по номеру строки.
procedure TForm1.LoadFavorites;
begin
  FreeAndNil(FFavorites);
  FFavorites := TStringList.Create;
  FFavorites.Sorted := True;
  FFavorites.Duplicates := dupIgnore;
  FFavorites.CaseSensitive := False;
  try
    if FileExists(ExtractFilePath(ParamStr(0)) + FavoritesFile) then
      FFavorites.LoadFromFile(ExtractFilePath(ParamStr(0)) + FavoritesFile);
  except
    // Файла может не быть при первом запуске — начинаем с пустого списка
  end;
end;

procedure TForm1.SaveFavorites;
begin
  try
    FFavorites.SaveToFile(ExtractFilePath(ParamStr(0)) + FavoritesFile);
  except
    // Не критично, если не удалось сохранить на диск
  end;
end;

function TForm1.IsRemovedServer(const IP: string): Boolean;
begin
  Result := Assigned(FRemovedServers) and (FRemovedServers.IndexOf(IP) >= 0);
end;

procedure TForm1.SaveRemovedServers;
begin
  try
    FRemovedServers.SaveToFile(ExtractFilePath(ParamStr(0)) + RemovedServersFile);
  except
  end;
end;

// Удаляет сервер из списка и запоминает его IP: при следующих обновлениях
// он не вернётся, даже если VPN Gate снова пришлёт его в выдаче. Нужно для
// серверов, которые подключаются, но через них ничего не открывается, — в
// «Быстром подключении» они иначе раз за разом оказывались бы первыми.
// Вернуть удалённые серверы можно в «Настройках».
procedure TForm1.MenuRemoveServerClick(Sender: TObject);
var
  IP: string;
  i: Integer;
begin
  if (FContextRow <= 0) or (FContextRow >= StringGrid1.RowCount) then Exit;
  IP := Trim(StringGrid1.Cells[1, FContextRow]);
  if IP = '' then Exit;

  if MessageDlg('Удалить сервер ' + IP + ' (' + StringGrid1.Cells[3, FContextRow] + ') из списка? ' +
       'Он больше не будет показываться, даже если снова придёт при обновлении. ' +
       'Вернуть удалённые серверы можно в «Настройках».',
       mtConfirmation, [mbYes, mbNo], 0) <> mrYes then Exit;

  // Если VPN поднят именно к этому серверу — сначала отключаемся
  if IP = FConnectedServerIP then
    MenuDisconnectSoftEtherClick(nil);

  FRemovedServers.Add(IP);
  SaveRemovedServers;
  for i := FMasterList.Count - 1 downto 0 do
    if Copy(FMasterList[i], 1, Length(IP) + 1) = IP + ',' then
      FMasterList.Delete(i);
  SaveListToFile;
  PopulateCountryCombo;
  RebuildGridFromMaster;
end;

procedure TForm1.RestoreRemovedServersClick(Sender: TObject);
begin
  if FRemovedServers.Count = 0 then Exit;
  if MessageDlg(Format('Вернуть удалённые серверы (%d)? Они снова появятся в списке ' +
       'при следующем «Обновить», если VPN Gate их пришлёт.', [FRemovedServers.Count]),
       mtConfirmation, [mbYes, mbNo], 0) <> mrYes then Exit;
  FRemovedServers.Clear;
  SaveRemovedServers;
  if Sender is TButton then
  begin
    TButton(Sender).Caption := 'Удалённых серверов нет';
    TButton(Sender).Enabled := False;
  end;
end;

function TForm1.IsFavorite(const IP: string): Boolean;
begin
  Result := Assigned(FFavorites) and (FFavorites.IndexOf(IP) >= 0);
end;

procedure TForm1.ToggleFavorite(const IP: string);
var
  Idx: Integer;
begin
  if (IP = '') or (not Assigned(FFavorites)) then Exit;

  Idx := FFavorites.IndexOf(IP);
  if Idx >= 0 then
    FFavorites.Delete(Idx)
  else
    FFavorites.Add(IP);

  SaveFavorites;

  if FFavoritesOnly then
    RebuildGridFromMaster // сервер мог как раз исчезнуть/появиться в отфильтрованном виде
  else
    StringGrid1.Invalidate; // иначе достаточно перерисовать маркер "★" у строки
end;

procedure TForm1.MenuToggleFavoriteClick(Sender: TObject);
var
  IP: string;
begin
  if (FContextRow <= 0) or (FContextRow >= StringGrid1.RowCount) then Exit;
  IP := Trim(StringGrid1.Cells[1, FContextRow]);
  ToggleFavorite(IP);
end;

procedure TForm1.ButtonInfoClick(Sender: TObject);
begin
  MessageDlg(
    'MyVPNGate — браузер и чекер публичных VPN-серверов VPN Gate.' + sLineBreak + sLineBreak +

    'Что делает программа:' + sLineBreak +
    '  • загружает актуальный список публичных серверов VPN Gate;' + sLineBreak +
    '  • проверяет их доступность (TCP-соединение) и показывает пинг, ' +
      'скорость и реальный протокол (TCP/UDP) каждого сервера;' + sLineBreak +
    '  • позволяет сохранить конфигурацию любого сервера в готовый файл .ovpn;' + sLineBreak +
    '  • умеет подключаться и отключаться от выбранного сервера прямо из ' +
      'программы через уже установленный SoftEther VPN Client, без ' +
      'переключения на другую программу.' + sLineBreak + sLineBreak +

    'Как пользоваться:' + sLineBreak +
    '  1. Кнопка «Обновить» — загрузить свежий список серверов.' + sLineBreak +
    '  2. Кнопка «Проверить серверы» — проверить доступность всех серверов ' +
      'из списка (можно и по одному — через контекстное меню).' + sLineBreak +
    '  3. Кнопка «Оставить только рабочие» — временно скрыть из таблицы ' +
      'серверы со статусом, отличным от «Работает!» (они не удаляются — ' +
      'повторное нажатие той же кнопки, теперь «Показать все серверы», ' +
      'возвращает их обратно).' + sLineBreak +
    '  4. Заголовки колонок IP / Порт / Страна / Пинг / Скорость кликабельны ' +
      '— сортируют таблицу, стрелка (▲/▼) показывает текущее направление.' + sLineBreak +
    '  5. Правая кнопка мыши на строке сервера — контекстное меню: ' +
      'скопировать IP или порт, перепроверить именно этот сервер, ' +
      'сохранить его .ovpn, подключиться или отключиться через SoftEther.' + sLineBreak +
    '  6. Строка сервера, к которому сейчас поднято SoftEther-подключение, ' +
      'подсвечивается зелёным и отмечается значком «●» рядом с IP.' + sLineBreak +
    '  7. В правой части статус-бара внизу окна — дата и время последнего ' +
      'обновления списка серверов кнопкой «Обновить».' + sLineBreak +
    '  8. Кнопка сворачивания окна прячет программу в трей (значок рядом с ' +
      'часами) вместо панели задач; вернуть окно — двойным кликом по ' +
      'значку или пунктом «Показать» его меню по правому клику.' + sLineBreak +
    '  9. Кнопка «Настройки» включает автоматическое обновление списка ' +
      'серверов по таймеру, позволяет задать интервал (в минутах) и ' +
      'запуск программы вместе с Windows (сразу свёрнутой в трей).' + sLineBreak +
    '  10. Список «Страна» и галочка «Только избранное» над таблицей ' +
      'фильтруют её по стране и/или показывают только отмеченные серверы.' + sLineBreak +
    '  11. Пункт контекстного меню «Добавить/Убрать из избранного» отмечает ' +
      'сервер значком «★» — такая отметка не пропадает при обновлении ' +
      'списка и сортировке (сверяется по IP).' + sLineBreak +
    '  12. Пункт «Быстрое подключение» в меню значка в трее сам выбирает ' +
      'сервер с лучшей заявленной скоростью среди проверенных рабочих и ' +
      'подключается к нему — без захода в окно программы. Если этот сервер ' +
      'на деле не подключается (бывает — публичные узлы VPN Gate ' +
      'непостоянны), программа сама пробует следующий по списку — и так по ' +
      'всем проверенным рабочим серверам, пока какой-нибудь не подключится ' +
      '(список ошибок — в подсказке статус-бара).' + sLineBreak +
    '  13. Пока подключение активно, статус-бар (и подсказка значка в трее) ' +
      'каждые 10 секунд показывает пинг до сервера и следит, жива ли сама ' +
      'VPN-сессия; в «Настройках» можно включить автоматическое ' +
      'переподключение к другому серверу при обрыве связи.' + sLineBreak +
    '  14. Программа сама проверяет на GitHub, нет ли новой версии (тихо, ' +
      'при запуске), и предложит открыть страницу загрузки, если она есть. ' +
      'Проверить вручную можно пунктом «Проверить обновления программы» в ' +
      'меню значка в трее. Сама себя программа не обновляет — только ' +
      'сообщает о новой версии.' + sLineBreak +
    '  15. Пункт «QR-код для Android» в контекстном меню сервера показывает ' +
      'QR-код с его адресом и портом — для будущего Android-приложения ' +
      'MyVPNGate (сам .ovpn в QR не помещается, а обычный OpenVPN Connect ' +
      'такой QR не распознает).' + sLineBreak + sLineBreak +

    'Статус «Работает!» означает только то, что TCP-порт сервера принял ' +
    'соединение — это не гарантирует рабочий VPN-туннель. Если конкретный ' +
    'сервер не подключается, попробуйте другой из списка, желательно с ' +
    'меньшим пингом и большей скоростью.' + sLineBreak + sLineBreak +

    'Подключение через SoftEther требует отдельно установленного SoftEther ' +
    'VPN Client — сама программа VPN-туннель не реализует, только ' +
    'автоматизирует подключение к уже работающему клиенту. Если он не ' +
    'найден, а рядом с программой лежит файл ' + SoftEtherInstallerFile + ' — ' +
    'будет предложено сразу запустить его.',
    mtInformation, [mbOK], 0);
end;

procedure TForm1.StringGrid1DblClick(Sender: TObject);
var
  IP, FullAddress: string;
  Row: Integer;
begin
  Row := StringGrid1.Row;
  if Row > 0 then
  begin
    IP := StringGrid1.Cells[1, Row]; // IP находится во 2-й колонке (индекс 1)
    if Trim(IP) <> '' then
    begin
      FullAddress := IP;
      Clipboard.AsText := FullAddress;
      ShowMessage('Адрес ' + FullAddress + ' скопирован в буфер обмена!');
    end;
  end;
end;

procedure TForm1.StringGrid1DrawCell(Sender: TObject; ACol, ARow: Integer;
  Rect: TRect; State: TGridDrawState);
var
  IsConnectedRow: Boolean;
  CellText: string;
  ProtoFlags: Integer;
begin
  if ARow = 0 then Exit;

  // Строка сервера, к которому сейчас поднято SoftEther-подключение —
  // сверяем по IP (колонка 1), а не по номеру строки, чтобы отметка не
  // "слетала" при сортировке/обновлении списка.
  IsConnectedRow := (FConnectedServerIP <> '') and
    (Trim(StringGrid1.Cells[1, ARow]) = FConnectedServerIP);

  if gdSelected in State then
    StringGrid1.Canvas.Brush.Color := $003A3A3A
  else if IsConnectedRow then
    StringGrid1.Canvas.Brush.Color := $00335522 // подсветка активного VPN-подключения
  else if ARow mod 2 = 0 then
    StringGrid1.Canvas.Brush.Color := $00252525
  else
    StringGrid1.Canvas.Brush.Color := $001E1E1E;

  StringGrid1.Canvas.FillRect(Rect);

  // Цвет текста для колонки статуса (индекс 7)
  if ACol = 7 then
  begin
    if StringGrid1.Cells[ACol, ARow] = 'Работает!' then
      StringGrid1.Canvas.Font.Color := $0066CC33
    else if StringGrid1.Cells[ACol, ARow] = 'Недоступен' then
      StringGrid1.Canvas.Font.Color := $005555FF
    else if StringGrid1.Cells[ACol, ARow] = 'Проверка...' then
      StringGrid1.Canvas.Font.Color := $0033CCFF
    else if StringGrid1.Cells[ACol, ARow] = 'В очереди' then
      StringGrid1.Canvas.Font.Color := clGray
    else
      StringGrid1.Canvas.Font.Color := clSilver;
    StringGrid1.Canvas.Font.Style := [fsBold];
  end
  else if IsConnectedRow and (ACol = 1) then
  begin
    StringGrid1.Canvas.Font.Color := $0066FF66;
    StringGrid1.Canvas.Font.Style := [fsBold];
  end
  else
  begin
    StringGrid1.Canvas.Font.Color := clWhite;
    StringGrid1.Canvas.Font.Style := [];
  end;

  // На IP-ячейке добавляем маркеры избранного/подключения — саму ячейку
  // (Cells[]) не трогаем, чтобы не сломать сортировку/сохранение/экспорт
  CellText := StringGrid1.Cells[ACol, ARow];

  // В колонке «Протокол» к транспорту OpenVPN (TCP/UDP) дописываем, какие
  // ещё протоколы поддерживает сервер (по странице vpngate.net). Сама ячейка
  // остаётся "TCP"/"UDP" — по ней работает остальная логика.
  if (ACol = 6) and Assigned(FServerProtocols) and
     FServerProtocols.TryGetValue(Trim(StringGrid1.Cells[1, ARow]), ProtoFlags) then
  begin
    if ProtoFlags = 0 then
      CellText := CellText + ' · только OpenVPN'
    else
    begin
      if (ProtoFlags and ProtoSoftEther) <> 0 then
        CellText := CellText + ' · SoftEther';
      if (ProtoFlags and ProtoSstp) <> 0 then
      begin
        if (ProtoFlags and ProtoSoftEther) <> 0 then
          CellText := CellText + ', SSTP'
        else
          CellText := CellText + ' · SSTP';
      end;
    end;
    if (ProtoFlags and ProtoSoftEther) = 0 then
      StringGrid1.Canvas.Font.Color := clGray; // SoftEther не подключится — приглушаем
  end;
  if ACol = 1 then
  begin
    if IsFavorite(Trim(StringGrid1.Cells[1, ARow])) then
      CellText := Chr(9733) + ' ' + CellText; // ★
    if IsConnectedRow then
      CellText := Chr(9679) + ' ' + CellText; // ●
  end;

  StringGrid1.Canvas.TextRect(Rect, Rect.Left + 8, Rect.Top + 6, CellText);
end;

procedure TForm1.UpdateStats;
var
  i, Total, Working: Integer;
begin
  Total := 0;
  Working := 0;

  for i := 1 to StringGrid1.RowCount - 1 do
  begin
    if Trim(StringGrid1.Cells[1, i]) <> '' then
    begin
      Inc(Total);
      if StringGrid1.Cells[7, i] = 'Работает!' then
        Inc(Working);
    end;
  end;

  StatusBar1.Panels[0].Text := 'Всего серверов: ' + IntToStr(Total);
  StatusBar1.Panels[1].Text := 'Работает: ' + IntToStr(Working);
end;

// Отображает в шапке таблицы стрелку, указывающую текущую колонку и направление
// сортировки (вверх/вниз). Символы стрелок заданы кодами (#9650/#9660), чтобы не
// зависеть от кодировки исходного файла.
procedure TForm1.UpdateSortHeaders;
var
  c: Integer;
begin
  for c := 1 to 5 do
  begin
    if c = FSortColumn then
    begin
      if FSortAscending then
        StringGrid1.Cells[c, 0] := ColHeaderBase[c] + ' ' + Chr(9650)
      else
        StringGrid1.Cells[c, 0] := ColHeaderBase[c] + ' ' + Chr(9660);
    end
    else
      StringGrid1.Cells[c, 0] := ColHeaderBase[c];
  end;
end;

// Сортирует текущее содержимое таблицы по FSortColumn/FSortAscending —
// используется и по клику на шапку колонки, и при перестроении таблицы
// после смены фильтра (RebuildGridFromMaster), чтобы выбранная сортировка
// не сбрасывалась при переключении фильтров.
procedure TForm1.ApplySort;
var
  i, j: Integer;
  TempRow: TArray<string>;
  Swapped: Boolean;
  Direction, Cmp: Integer;
  Va, Vb: Double;
begin
  if FSortColumn = -1 then Exit;

  if FSortAscending then
    Direction := 1
  else
    Direction := -1;

  SetLength(TempRow, StringGrid1.ColCount);

  repeat
    Swapped := False;
    for i := 1 to StringGrid1.RowCount - 2 do
    begin
      if Trim(StringGrid1.Cells[1, i]) = '' then Break;

      // IP (1) — сравнение по октетам; Порт (2) и Пинг (4) — целые числа;
      // Скорость (5) — дробное число; Страна (3) — обычный текст
      case FSortColumn of
        1: Cmp := CompareIP(StringGrid1.Cells[FSortColumn, i], StringGrid1.Cells[FSortColumn, i + 1]);
        2, 4: Cmp := StrToIntDef(StringGrid1.Cells[FSortColumn, i], 0) -
                     StrToIntDef(StringGrid1.Cells[FSortColumn, i + 1], 0);
        5:
          begin
            Va := StrToFloatDef(StringGrid1.Cells[FSortColumn, i], 0);
            Vb := StrToFloatDef(StringGrid1.Cells[FSortColumn, i + 1], 0);
            if Va > Vb then Cmp := 1
            else if Va < Vb then Cmp := -1
            else Cmp := 0;
          end;
      else
        Cmp := AnsiCompareText(StringGrid1.Cells[FSortColumn, i], StringGrid1.Cells[FSortColumn, i + 1]);
      end;

      if Cmp * Direction > 0 then
      begin
        for j := 0 to StringGrid1.ColCount - 1 do
        begin
          TempRow[j] := StringGrid1.Cells[j, i];
          StringGrid1.Cells[j, i] := StringGrid1.Cells[j, i + 1];
          StringGrid1.Cells[j, i + 1] := TempRow[j];
        end;
        Swapped := True;
      end;
    end;
  until not Swapped;

  // Перенумеровываем колонку № (индекс 0) после сортировки
  for i := 1 to StringGrid1.RowCount - 1 do
  begin
    if Trim(StringGrid1.Cells[1, i]) <> '' then
      StringGrid1.Cells[0, i] := IntToStr(i)
    else
      StringGrid1.Cells[0, i] := '';
  end;
end;

procedure TForm1.StringGrid1MouseDown(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
var
  ACol, ARow: Integer;
  HasRow: Boolean;
  ScreenPt: TPoint;
begin
  StringGrid1.MouseToCell(X, Y, ACol, ARow);

  // Правая кнопка — показываем контекстное меню сами, по нажатию мыши.
  // Раньше это делалось через OnContextPopup (реагирует на WM_CONTEXTMENU),
  // но в некоторых конфигурациях VCL это сообщение до грида не доходит
  // вовсе, и ни выделение строки, ни меню не появлялись. OnMouseDown
  // срабатывает всегда, поэтому теперь используем только его.
  if Button = mbRight then
  begin
    if (ARow <= 0) or (ARow >= StringGrid1.RowCount) then Exit;

    StringGrid1.Row := ARow;
    FContextRow := ARow;

    HasRow := Trim(StringGrid1.Cells[1, ARow]) <> '';
    MenuCopyIP.Enabled := HasRow;
    MenuCopyPort.Enabled := HasRow;
    MenuRecheckServer.Enabled := HasRow;
    MenuSaveOvpn.Enabled := HasRow;
    MenuShowQR.Enabled := HasRow;
    MenuConnectSoftEther.Enabled := HasRow;
    MenuConnectSstp.Enabled := HasRow;

    MenuToggleFavorite.Enabled := HasRow;
    MenuRemoveServer.Enabled := HasRow;
    if HasRow and IsFavorite(Trim(StringGrid1.Cells[1, ARow])) then
      MenuToggleFavorite.Caption := 'Убрать из избранного'
    else
      MenuToggleFavorite.Caption := 'Добавить в избранное';

    // X, Y в OnMouseDown — координаты относительно самого грида (клиентские),
    // а Popup ждёт экранные — переводим через ClientToScreen.
    ScreenPt := StringGrid1.ClientToScreen(Point(X, Y));
    PopupMenu1.PopupComponent := StringGrid1;
    PopupMenu1.Popup(ScreenPt.X, ScreenPt.Y);
    Exit;
  end;

  if Button <> mbLeft then Exit;

  // Клик по шапке (строка 0) для колонок IP (1), Порт (2), Страна (3),
  // Пинг (4) и Скорость (5). Повторный клик по той же колонке меняет
  // направление сортировки.
  if (ARow = 0) and (ACol >= 1) and (ACol <= 5) then
  begin
    if FSortColumn = ACol then
      FSortAscending := not FSortAscending
    else
    begin
      FSortColumn := ACol;
      FSortAscending := True;
    end;

    ApplySort;
    UpdateSortHeaders;
  end;
end;

procedure TForm1.MenuCopyIPClick(Sender: TObject);
begin
  if (FContextRow > 0) and (FContextRow < StringGrid1.RowCount) then
    Clipboard.AsText := StringGrid1.Cells[1, FContextRow];
end;

procedure TForm1.MenuCopyPortClick(Sender: TObject);
begin
  if (FContextRow > 0) and (FContextRow < StringGrid1.RowCount) then
    Clipboard.AsText := StringGrid1.Cells[2, FContextRow];
end;

procedure TForm1.MenuRecheckServerClick(Sender: TObject);
begin
  if (FContextRow > 0) and (FContextRow < StringGrid1.RowCount) and
     (Trim(StringGrid1.Cells[1, FContextRow]) <> '') then
    StartCheckForRow(FContextRow);
end;

procedure TForm1.MenuSaveOvpnClick(Sender: TObject);
begin
  SaveOvpnForRow(FContextRow);
end;

// Сохраняет на диск декодированный .ovpn-конфиг сервера из строки ARow.
// Конфигурация доступна только для серверов, полученных при последнем
// обновлении списка (кнопка «Обновить») — именно тогда VPN Gate присылает
// закодированный в base64 OpenVPN-конфиг, который мы декодируем и храним
// в памяти для последующего экспорта.
procedure TForm1.SaveOvpnForRow(ARow: Integer);
var
  IP, Cfg: string;
begin
  if (ARow <= 0) or (ARow >= StringGrid1.RowCount) then Exit;

  IP := Trim(StringGrid1.Cells[1, ARow]);
  if IP = '' then Exit;

  if (FOvpnConfigs = nil) or (not FOvpnConfigs.TryGetValue(IP, Cfg)) or (Trim(Cfg) = '') then
  begin
    ShowMessage('Конфигурация .ovpn для ' + IP + ' недоступна. Сначала обновите список серверов кнопкой «Обновить».');
    Exit;
  end;

  SaveDialog1.FileName := IP + '.ovpn';
  if SaveDialog1.Execute then
  begin
    try
      TFile.WriteAllText(SaveDialog1.FileName, Cfg, TEncoding.UTF8);
      ShowMessage('Файл ' + ExtractFileName(SaveDialog1.FileName) + ' успешно сохранен.');
    except
      on E: Exception do
        ShowMessage('Не удалось сохранить файл: ' + E.Message);
    end;
  end;
end;

// QR специально кодирует только "IP:Порт" сервера, а не сам .ovpn целиком —
// у полного конфига внутри вшиты сертификат, ключ и CA (несколько КБ base64),
// это не помещается в надёжно сканируемый QR-код. Обычный OpenVPN Connect
// такой QR тоже не распознает — предполагается, что его будет читать
// отдельное будущее Android-приложение MyVPNGate, которое само достанет
// актуальный конфиг с сервера VPN Gate по этому IP в момент сканирования.
procedure TForm1.MenuShowQRClick(Sender: TObject);
var
  IP: string;
  Port: Integer;
begin
  if (FContextRow <= 0) or (FContextRow >= StringGrid1.RowCount) then Exit;
  IP := Trim(StringGrid1.Cells[1, FContextRow]);
  if IP = '' then Exit;

  Port := StrToIntDef(StringGrid1.Cells[2, FContextRow], 443);
  TQRCodeFetchThread.Create(Self, IP + ':' + IntToStr(Port));
end;

procedure TForm1.ShowServerQRCode(const QRText: string; const ImageBytes: TBytes; Success: Boolean);
var
  Dlg: TForm;
  Img: TImage;
  LblText, LblHint: TLabel;
  BtnClose: TButton;
  Stream: TMemoryStream;
  Png: TPngImage;
begin
  if not Success then
  begin
    ShowMessage('Не удалось получить QR-код. Проверьте подключение к интернету.');
    Exit;
  end;

  Dlg := TForm.Create(Self);
  try
    Dlg.Caption := 'QR-код сервера';
    Dlg.BorderStyle := bsDialog;
    Dlg.Position := poOwnerFormCenter;
    Dlg.Font := Self.Font;
    Dlg.ClientWidth := 340;
    Dlg.ClientHeight := 420;

    LblText := TLabel.Create(Dlg);
    LblText.Parent := Dlg;
    LblText.SetBounds(16, 16, 308, 16);
    LblText.Caption := QRText;
    LblText.Font.Style := [fsBold];

    Img := TImage.Create(Dlg);
    Img.Parent := Dlg;
    Img.SetBounds(20, 44, 300, 300);
    Img.Stretch := True;
    Img.Proportional := True;

    Stream := TMemoryStream.Create;
    try
      if Length(ImageBytes) > 0 then
        Stream.WriteBuffer(ImageBytes[0], Length(ImageBytes));
      Stream.Position := 0;
      Png := TPngImage.Create;
      try
        Png.LoadFromStream(Stream);
        Img.Picture.Graphic := Png;
      finally
        Png.Free;
      end;
    finally
      Stream.Free;
    end;

    LblHint := TLabel.Create(Dlg);
    LblHint.Parent := Dlg;
    LblHint.SetBounds(16, 352, 308, 32);
    LblHint.WordWrap := True;
    LblHint.Caption := 'QR-код содержит только IP и порт сервера — для будущего ' +
      'Android-приложения MyVPNGate. Обычным OpenVPN Connect его прочитать не получится.';

    BtnClose := TButton.Create(Dlg);
    BtnClose.Parent := Dlg;
    BtnClose.Caption := 'Закрыть';
    BtnClose.ModalResult := mrOk;
    BtnClose.Default := True;
    BtnClose.SetBounds(Dlg.ClientWidth - 96, Dlg.ClientHeight - 40, 80, 28);

    Dlg.ShowModal;
  finally
    Dlg.Free;
  end;
end;

// Показывает текст в третьей панели статус-бара (статус SoftEther-подключения)
// Details — необязательные подробности (например, список серверов с
// ошибками), которые не влезают в строку: они показываются во всплывающей
// подсказке статус-бара вместе с самим текстом
procedure TForm1.SetVpnStatusText(const S: string; const Details: string);
begin
  if StatusBar1.Panels.Count > 2 then
    StatusBar1.Panels[2].Text := S;
  // Полный текст — во всплывающей подсказке, если он всё же не влез в панель
  if Details <> '' then
    StatusBar1.Hint := S + sLineBreak + sLineBreak + Details
  else
    StatusBar1.Hint := S;
  StatusBar1.ShowHint := S <> '';
  UpdateQuickButton; // статус меняется при каждом шаге подключения — кнопка следом

  // Дублируем в подсказку значка трея — это единственное, что видно, пока
  // окно свёрнуто
  if S = '' then
    TrayIcon1.Hint := 'MyVPNGate'
  else
    TrayIcon1.Hint := 'MyVPNGate' + sLineBreak + S;
end;

// Запоминает IP сервера, к которому сейчас поднято SoftEther-подключение
// (пустая строка — подключения нет), и просит таблицу перерисоваться, чтобы
// строка с этим IP сразу подсветилась в StringGrid1DrawCell. Храним именно
// IP, а не номер строки — номер после сортировки/обновления списка теряет
// смысл, а IP остаётся верным ориентиром независимо от порядка строк.
procedure TForm1.SetConnectedServerIP(const IP: string);
begin
  FConnectedServerIP := IP;
  UpdateQuickButton;

  // Цель графика пинга (сервер VPN или адрес из настроек) сменится со
  // следующего замера — делаем его сразу, чтобы график не ждал интервала
  if Assigned(FPingGraphTimer) and FPingGraphTimer.Enabled then
    PingGraphTimerTick(nil);

  // Новое "поколение" отменяет результаты любых проверок связи, запущенных
  // для предыдущего состояния (см. TConnectionMonitorThread), и запускает
  // (или останавливает) сам мониторинг
  Inc(FConnectionGeneration);
  FConsecutiveDrops := 0;
  FReconnecting := False;
  PingTimer.Enabled := (IP <> '');

  // Реальное подключение состоялось — если оно шло через каскад перебора
  // серверов, он своё дело сделал и больше не нужен. Проверяем именно
  // IP <> '', а не полагаемся на сам факт вызова: TSoftEtherThread вызывает
  // этот же метод с '' и в начале КАЖДОЙ попытки (чтобы снять старую
  // отметку) — если чистить каскад и на это тоже, он оборвётся на первом
  // же шаге.
  if IP <> '' then
    FreeAndNil(FCascadeAttemptIPs);

  StringGrid1.Invalidate;
end;

// Находит vpncmd.exe (утилита управления SoftEther VPN Client): сначала
// проверяет путь, сохранённый при прошлом запуске, затем стандартные пути
// установки, и только если не нашла — один раз спрашивает пользователя и
// запоминает выбранный путь на будущее.
function TForm1.LocateVpnCmd: string;
const
  CommonPaths: array[0..1] of string = (
    'C:\Program Files\SoftEther VPN Client\vpncmd.exe',
    'C:\Program Files (x86)\SoftEther VPN Client\vpncmd.exe'
  );
var
  CacheFile, Candidate, InstallerPath: string;
  SL: TStringList;
  i: Integer;
begin
  Result := '';

  CacheFile := ExtractFilePath(ParamStr(0)) + VpnCmdPathCacheFile;
  if FileExists(CacheFile) then
  begin
    SL := TStringList.Create;
    try
      SL.LoadFromFile(CacheFile);
      if SL.Count > 0 then
      begin
        Candidate := Trim(SL[0]);
        if (Candidate <> '') and FileExists(Candidate) then
          Exit(Candidate);
      end;
    finally
      SL.Free;
    end;
  end;

  for i := 0 to High(CommonPaths) do
    if FileExists(CommonPaths[i]) then
      Exit(CommonPaths[i]);

  // SoftEther VPN Client не найден. Если рядом с программой лежит его
  // установщик (SoftEtherInstallerFile) — предлагаем запустить именно его,
  // вместо того чтобы сразу отправлять пользователя искать vpncmd.exe
  // вручную. Сам установщик — окно другого приложения, ждать его завершения
  // тут не пытаемся: пользователь ставит SoftEther в своём темпе и заново
  // нажимает на нужное действие после установки.
  InstallerPath := ExtractFilePath(ParamStr(0)) + SoftEtherInstallerFile;
  if FileExists(InstallerPath) then
  begin
    if MessageDlg('SoftEther VPN Client не найден — похоже, он ещё не установлен. ' +
         'Рядом с программой есть его установщик. Запустить его сейчас?' + sLineBreak + sLineBreak +
         'После установки нажмите на это же действие ещё раз.',
         mtConfirmation, [mbYes, mbNo], 0) = mrYes then
    begin
      try
        ShellExecute(0, nil, PChar(InstallerPath), nil,
          PChar(ExtractFilePath(InstallerPath)), SW_SHOWNORMAL);
      except
        on E: Exception do
          ShowMessage('Не удалось запустить установщик: ' + E.Message);
      end;
      Exit(''); // vpncmd.exe появится только после того, как установка реально завершится
    end;
  end;

  if MessageDlg('Не найден vpncmd.exe (утилита SoftEther VPN Client). Указать путь к нему вручную?',
       mtConfirmation, [mbYes, mbNo], 0) = mrYes then
  begin
    if OpenDialog1.Execute then
    begin
      Result := OpenDialog1.FileName;
      SL := TStringList.Create;
      try
        SL.Add(Result);
        SL.SaveToFile(CacheFile);
      finally
        SL.Free;
      end;
    end;
  end;
end;

// Настройка аккаунта SoftEther через vpncmd требует повышенных прав — без
// них AccountCreate/AccountSet отрабатывают "успешно", но по факту ничего
// не сохраняют. Если прав нет, один раз предлагаем перезапуститься через UAC.
function TForm1.EnsureElevatedForSoftEther: Boolean;
begin
  Result := IsRunningElevated;
  if not Result then
  begin
    if MessageDlg('Настройка подключения SoftEther требует прав администратора. ' +
         'Перезапустить программу от имени администратора?',
         mtConfirmation, [mbYes, mbNo], 0) = mrYes then
      RelaunchElevated; // при согласии текущий процесс завершится сам
  end;
end;

procedure TForm1.LoadHostNames;
var
  SL: TStringList;
  i: Integer;
  FileName: string;
begin
  FileName := ExtractFilePath(ParamStr(0)) + HostNamesFile;
  if not FileExists(FileName) then Exit;
  SL := TStringList.Create;
  try
    try
      SL.LoadFromFile(FileName);
      for i := 0 to SL.Count - 1 do
        if (SL.Names[i] <> '') and (SL.ValueFromIndex[i] <> '') then
          FHostNames.AddOrSetValue(SL.Names[i], SL.ValueFromIndex[i]);
    except
      // повреждённый файл — просто работаем без него до следующего «Обновить»
    end;
  finally
    SL.Free;
  end;
end;

procedure TForm1.SaveHostNames;
var
  SL: TStringList;
  Pair: TPair<string, string>;
begin
  if FHostNames = nil then Exit;
  SL := TStringList.Create;
  try
    for Pair in FHostNames do
      SL.Add(Pair.Key + '=' + Pair.Value);
    try
      SL.SaveToFile(ExtractFilePath(ParamStr(0)) + HostNamesFile);
    except
    end;
  finally
    SL.Free;
  end;
end;

procedure TForm1.LoadServerProtocols;
var
  SL: TStringList;
  i: Integer;
  FileName: string;
begin
  FileName := ExtractFilePath(ParamStr(0)) + ServerProtocolsFile;
  if not FileExists(FileName) then Exit;
  SL := TStringList.Create;
  try
    try
      SL.LoadFromFile(FileName);
      for i := 0 to SL.Count - 1 do
        if SL.Names[i] <> '' then
          FServerProtocols.AddOrSetValue(SL.Names[i], StrToIntDef(SL.ValueFromIndex[i], 0));
    except
      // повреждённый файл — просто работаем без пометок до следующего «Обновить»
    end;
  finally
    SL.Free;
  end;
end;

procedure TForm1.SaveServerProtocols;
var
  SL: TStringList;
  Pair: TPair<string, Integer>;
begin
  if FServerProtocols = nil then Exit;
  SL := TStringList.Create;
  try
    for Pair in FServerProtocols do
      SL.Add(Pair.Key + '=' + IntToStr(Pair.Value));
    try
      SL.SaveToFile(ExtractFilePath(ParamStr(0)) + ServerProtocolsFile);
    except
    end;
  finally
    SL.Free;
  end;
end;

// True — точно известно, что сервер НЕ поддерживает протокол Proto. Если
// сведений о сервере нет (страница VPN Gate не загрузилась), считаем, что
// поддерживает — лучше попробовать, чем молча пропустить рабочий сервер.
function TForm1.ServerLacksProtocol(const IP: string; Proto: Integer): Boolean;
var
  Flags: Integer;
begin
  Result := Assigned(FServerProtocols) and FServerProtocols.TryGetValue(IP, Flags) and
    ((Flags and Proto) = 0);
end;

procedure TForm1.MenuConnectSstpClick(Sender: TObject);
var
  IP, HostName, Address: string;
  Port: Integer;
begin
  if (FContextRow <= 0) or (FContextRow >= StringGrid1.RowCount) then Exit;
  IP := Trim(StringGrid1.Cells[1, FContextRow]);
  if IP = '' then Exit;

  if ServerLacksProtocol(IP, ProtoSstp) and
     (MessageDlg('По данным vpngate.net сервер ' + IP + ' не поддерживает SSTP — ' +
       'подключиться к нему так, скорее всего, не получится. Всё равно попробовать?',
       mtConfirmation, [mbYes, mbNo], 0) <> mrYes) then
    Exit;

  // Сертификат сервера выписан на имя хоста, поэтому подключиться по IP
  // Windows не даст — без имени SSTP невозможен
  if (FHostNames = nil) or (not FHostNames.TryGetValue(IP, HostName)) or (HostName = '') then
  begin
    ShowMessage('Для SSTP нужно имя хоста сервера, а для ' + IP + ' оно неизвестно. ' +
      'Нажмите «Обновить», чтобы загрузить свежий список серверов, и попробуйте снова.');
    Exit;
  end;

  if (FConnectedServerIP <> '') and not FSstpInUse then
  begin
    ShowMessage('Сейчас активно подключение через SoftEther. Сначала отключите его, затем подключайтесь через SSTP.');
    Exit;
  end;

  // SSTP — это TCP: публичные узлы VPN Gate принимают его на тех же TCP-портах,
  // что и SoftEther, поэтому порт выбираем так же (UDP-порт OpenVPN не подходит)
  Port := StrToIntDef(StringGrid1.Cells[2, FContextRow], 443);
  if SameText(Trim(StringGrid1.Cells[6, FContextRow]), 'UDP') then
    Port := 443;
  Address := HostName;
  if Port <> 443 then
    Address := Address + ':' + IntToStr(Port); // Windows понимает порт прямо в адресе сервера

  FreeAndNil(FCascadeAttemptIPs);
  FSstpInUse := True;
  TSstpThread.Create(Self, ssaConnect, IP, Address);
end;

procedure TForm1.MenuConnectSoftEtherClick(Sender: TObject);
var
  IP: string;
  Port: Integer;
begin
  if (FContextRow <= 0) or (FContextRow >= StringGrid1.RowCount) then Exit;
  IP := Trim(StringGrid1.Cells[1, FContextRow]);
  if IP = '' then Exit;

  // Порт из таблицы (тот же, что и для OpenVPN) — на практике публичные узлы
  // VPN Gate слушают нативный протокол SoftEther на том же порту, что и
  // OpenVPN (одно и то же соединение определяет протокол по первым байтам).
  // Фиксированный 443 подходит не всегда — подтверждено на практике: с ним
  // подключение к части серверов не проходит, а с их собственным портом — да.
  Port := StrToIntDef(StringGrid1.Cells[2, FContextRow], 443);
  // ...но только если это TCP-порт: у серверов с протоколом UDP в таблице
  // стоит UDP-порт OpenVPN, а SoftEther подключается исключительно по TCP —
  // на UDP-порт такое подключение не пройдёт никогда. Для них берём 443,
  // который публичные узлы VPN Gate слушают по умолчанию.
  if SameText(Trim(StringGrid1.Cells[6, FContextRow]), 'UDP') then
    Port := 443;

  if ServerLacksProtocol(IP, ProtoSoftEther) and
     (MessageDlg('По данным vpngate.net сервер ' + IP + ' не поддерживает протокол SoftEther ' +
       '(SSL-VPN) — подключиться к нему так, скорее всего, не получится. Всё равно попробовать?',
       mtConfirmation, [mbYes, mbNo], 0) <> mrYes) then
    Exit;

  // Явный ручной выбор конкретного сервера — если вдруг ещё шёл каскад
  // перебора (например, от предыдущего «Быстрого подключения»), он тут
  // неуместен: пользователь сам выбрал сервер, подменять его не нужно.
  FreeAndNil(FCascadeAttemptIPs);
  ConnectToServer(IP, Port);
end;

// Общая точка входа для подключения через SoftEther — используется и
// контекстным меню, и «Быстрым подключением» из трея, и автопереподключением
procedure TForm1.ConnectToServer(const IP: string; APort: Integer);
begin
  if IP = '' then Exit;
  if not EnsureElevatedForSoftEther then Exit;

  // Два VPN сразу не нужны — если было поднято SSTP-подключение, опускаем его
  if FSstpInUse then
    TSstpThread.Create(Self, ssaDisconnect, '', '');

  if FVpnCmdPath = '' then
    FVpnCmdPath := LocateVpnCmd;
  if FVpnCmdPath = '' then
  begin
    ShowMessage('Без vpncmd.exe автоматическое подключение через SoftEther недоступно.');
    Exit;
  end;

  TSoftEtherThread.Create(Self, seaConnect, IP, APort);
end;

// Находит в FMasterList сервер со статусом «Работает!» с наибольшей
// заявленной скоростью (пинг — как второй критерий при равной скорости).
// ExcludeIP позволяет исключить конкретный сервер — например, тот, с
// которым только что оборвалась связь, при автопереподключении.
// Подходит ли сервер (строка FMasterList, разбитая на поля) для перебора
// «Быстрого подключения» / автопереподключения
function TForm1.IsCascadeCandidate(const Cols: TArray<string>; const ExcludeIP: string;
  ExcludeIPs: TStrings): Boolean;
begin
  Result := False;
  if Length(Cols) < 7 then Exit;
  if Cols[6] <> 'Работает!' then Exit;
  if (ExcludeIP <> '') and (Cols[0] = ExcludeIP) then Exit;
  if Assigned(ExcludeIPs) and (ExcludeIPs.IndexOf(Cols[0]) >= 0) then Exit;
  // Каскад подключается через SoftEther — серверы без SSL-VPN пропускаем,
  // иначе на них впустую уходят попытки перебора
  if ServerLacksProtocol(Cols[0], ProtoSoftEther) then Exit;
  // Те же фильтры, что и у таблицы: «Быстрое подключение» выбирает среди
  // того, что пользователь видит (например, только японские серверы)
  if (FFilterCountry <> '') and (Cols[2] <> FFilterCountry) then Exit;
  if FFavoritesOnly and (not IsFavorite(Cols[0])) then Exit;
  // Страны, отмеченные в «Настройках» как пропускаемые — кроме случая, когда
  // пользователь сам выбрал именно эту страну в фильтре таблицы
  if Assigned(FSkipCountries) and (FSkipCountries.IndexOf(Cols[2]) >= 0) and
     (Cols[2] <> FFilterCountry) then Exit;
  Result := True;
end;

function TForm1.CountCascadeCandidates(ExcludeIPs: TStrings): Integer;
var
  i: Integer;
begin
  Result := 0;
  for i := 0 to FMasterList.Count - 1 do
    if IsCascadeCandidate(FMasterList[i].Split([',']), '', ExcludeIPs) then
      Inc(Result);
end;

function TForm1.FindBestServerRow(out IP: string; out Port: Integer; const ExcludeIP: string;
  ExcludeIPs: TStrings): Boolean;
var
  i: Integer;
  Cols: TArray<string>;
  Speed: Double;
  Ping: Integer;
  BestSpeed: Double;
  BestPing: Integer;
begin
  Result := False;
  IP := '';
  Port := 0;
  BestSpeed := -1;
  BestPing := MaxInt;

  for i := 0 to FMasterList.Count - 1 do
  begin
    Cols := FMasterList[i].Split([',']);
    if not IsCascadeCandidate(Cols, ExcludeIP, ExcludeIPs) then Continue;

    // Скорость хранится с точкой ("255.4"); без явного формата на русской
    // Windows (разделитель — запятая) она читалась как 0 у всех серверов, и
    // «лучший» сервер на деле выбирался только по пингу
    Speed := StrToFloatDef(Cols[4], 0, TFormatSettings.Invariant);
    Ping := StrToIntDef(Cols[3], MaxInt);

    if (not Result) or (Speed > BestSpeed) or
       ((Speed = BestSpeed) and (Ping < BestPing)) then
    begin
      BestSpeed := Speed;
      BestPing := Ping;
      IP := Cols[0];
      Port := StrToIntDef(Cols[1], 443);
      if SameText(Cols[5], 'UDP') then
        Port := 443; // SoftEther работает только по TCP (см. MenuConnectSoftEtherClick)
      Result := True;
    end;
  end;
end;

procedure TForm1.MenuTrayQuickConnectClick(Sender: TObject);
var
  IP: string;
  Port: Integer;
begin
  if not FindBestServerRow(IP, Port) then
  begin
    if (FFilterCountry <> '') or FFavoritesOnly then
      ShowMessage('Среди серверов, подходящих под фильтр (страна / «Только избранное»), ' +
        'нет ни одного проверенного рабочего с поддержкой SoftEther. Снимите фильтр ' +
        'или нажмите «Проверить серверы».')
    else if Assigned(FSkipCountries) and (FSkipCountries.Count > 0) then
      ShowMessage('Нет ни одного проверенного рабочего сервера с поддержкой SoftEther ' +
        'среди стран, которые не пропускаются (см. «Настройки»). Нажмите «Проверить серверы» ' +
        'или уберите часть стран из пропускаемых.')
    else
      ShowMessage('Нет ни одного проверенного рабочего сервера с поддержкой SoftEther. ' +
        'Сначала нажмите «Проверить серверы».');
    Exit;
  end;
  StartCascadeConnect('');
  UpdateQuickButton;
end;

// Надпись кнопки быстрого подключения по текущему состоянию
procedure TForm1.UpdateQuickButton;
begin
  if not Assigned(FQuickButton) then Exit;
  if Assigned(FCascadeAttemptIPs) then
    FQuickButton.Caption := Format('Остановить перебор (%d/%d)',
      [FCascadeResults.Count + 1, FCascadeResults.Count + 1 + FCascadeRemaining])
  else if FConnectedServerIP <> '' then
    FQuickButton.Caption := 'Отключить VPN'
  else
    FQuickButton.Caption := 'Быстрое подключение';
end;

procedure TForm1.QuickButtonClick(Sender: TObject);
begin
  if Assigned(FCascadeAttemptIPs) then
  begin
    // Остановить перебор: текущую попытку тоже обрываем
    FreeAndNil(FCascadeAttemptIPs);
    MenuDisconnectSoftEtherClick(nil);
  end
  else if FConnectedServerIP <> '' then
    MenuDisconnectSoftEtherClick(nil)
  else
    MenuTrayQuickConnectClick(nil);
  UpdateQuickButton;
end;

procedure TForm1.MenuTrayCheckUpdateClick(Sender: TObject);
begin
  TAppUpdateCheckThread.Create(Self, False);
end;

// Подбирает следующий лучший сервер (кроме того, с которым только что
// оборвалась связь) и переподключается к нему
procedure TForm1.ReconnectToNextBestServer(const ExcludeIP: string);
begin
  StartCascadeConnect(ExcludeIP);
end;

// Запускает перебор рабочих серверов: пробует лучший по заявленной скорости,
// и если он не подключается (см. HandleConnectAttemptFailed) — следующий, и
// так по всем подходящим серверам. Используется «Быстрым подключением» и
// автопереподключением при обрыве; обычное подключение к конкретному
// серверу из контекстного меню каскад не запускает — там сервер выбирает
// сам пользователь, и подменять его молча было бы неожиданно.
procedure TForm1.StartCascadeConnect(const InitialExcludeIP: string);
begin
  FreeAndNil(FCascadeAttemptIPs);
  FCascadeAttemptIPs := TStringList.Create;
  FCascadeResults.Clear;
  if InitialExcludeIP <> '' then
    FCascadeAttemptIPs.Add(InitialExcludeIP);
  // Пробуем все подходящие проверенные серверы (от самых быстрых): «зелёный»
  // статус — лишь открытый порт, и рабочим может оказаться любой из них.
  // Остановить перебор можно кнопкой «Остановить перебор».
  FCascadeRemaining := CountCascadeCandidates(FCascadeAttemptIPs);
  TryNextCascadeCandidate;
end;

procedure TForm1.TryNextCascadeCandidate;
var
  IP: string;
  Port: Integer;
begin
  if not Assigned(FCascadeAttemptIPs) then Exit;

  if FCascadeRemaining <= 0 then
  begin
    FinishCascadeWithFailure(Format('VPN: не удалось подключиться ни к одному из %d серверов',
      [FCascadeResults.Count]));
    Exit;
  end;

  if not FindBestServerRow(IP, Port, '', FCascadeAttemptIPs) then
  begin
    if FCascadeResults.Count > 0 then
      FinishCascadeWithFailure(Format('VPN: больше нет проверенных рабочих серверов — ' +
        'не подключился ни один из %d', [FCascadeResults.Count]))
    else
      FinishCascadeWithFailure('VPN: больше нет проверенных рабочих серверов для подключения');
    Exit;
  end;

  FCascadeAttemptIPs.Add(IP);
  Dec(FCascadeRemaining);
  ConnectToServer(IP, Port);
end;

// Вызывается, когда ИМЕННО ЭТА попытка подключения провалилась (см.
// TSoftEtherThread.SyncConnectFailed) — если она была частью каскада,
// пробуем следующий сервер; если нет (ручной выбор из контекстного меню) —
// ничего не делаем, пользователь уже увидел текст ошибки в статус-баре.
procedure TForm1.HandleConnectAttemptFailed(const FailedIP, Reason: string; Fatal: Boolean);
begin
  if not Assigned(FCascadeAttemptIPs) then Exit;
  if Reason <> '' then
    FCascadeResults.Add(FailedIP + ' — ' + Reason)
  else
    FCascadeResults.Add(FailedIP + ' — ошибка подключения');
  // Ошибка самого SoftEther (не сервера) повторится на любом сервере —
  // перебор останавливаем сразу, с понятным итогом
  if Fatal then
  begin
    FinishCascadeWithFailure('VPN: перебор остановлен — SoftEther не смог начать подключение');
    Exit;
  end;
  TryNextCascadeCandidate;
end;

// Каскад перебора закончился ничем: в строке статуса — итог, а какие
// серверы пробовались и почему каждый не подключился — во всплывающей
// подсказке статус-бара (наведите мышь) и в softether_log.txt
procedure TForm1.FinishCascadeWithFailure(const Headline: string);
var
  Details: string;
  i: Integer;
begin
  Details := '';
  for i := 0 to FCascadeResults.Count - 1 do
  begin
    if Details <> '' then Details := Details + sLineBreak;
    Details := Details + IntToStr(i + 1) + '. ' + FCascadeResults[i];
  end;

  if Details <> '' then
  begin
    SetVpnStatusText(Headline + ' (наведите мышь — список ошибок)', Details);
    AppendSoftEtherLog(Headline + ':' + sLineBreak + Details);
  end
  else
    SetVpnStatusText(Headline);
  FreeAndNil(FCascadeAttemptIPs);
  UpdateQuickButton;
end;

// Результат фоновой проверки активного подключения (см.
// TConnectionMonitorThread) — решает, жива ли связь, и что делать при обрыве
procedure TForm1.HandleMonitorResult(SessionAlive: Boolean; const PingText: string);
const
  MaxConsecutiveDrops = 2; // подряд неудачных проверок, прежде чем считать связь оборванной
var
  FailedIP: string;
begin
  if SessionAlive then
  begin
    FConsecutiveDrops := 0;
    SetVpnStatusText('VPN: подключено к ' + FConnectedServerIP + ' (пинг: ' + PingText + ' мс)');
    Exit;
  end;

  Inc(FConsecutiveDrops);

  if FConsecutiveDrops < MaxConsecutiveDrops then
  begin
    SetVpnStatusText('VPN: ' + FConnectedServerIP + ' не отвечает, проверяю...');
    Exit;
  end;

  if FReconnecting then Exit; // переподключение уже запущено этой же серией неудачных проверок

  FailedIP := FConnectedServerIP;
  // Автопереподключение перебирает серверы через SoftEther — для SSTP
  // (который выбирают как раз тогда, когда SoftEther не проходит) оно
  // бессмысленно, поэтому только сообщаем об обрыве
  if FAutoReconnectEnabled and not FSstpInUse then
  begin
    FReconnecting := True;
    SetVpnStatusText('VPN: связь с ' + FailedIP + ' потеряна, переподключение...');
    ReconnectToNextBestServer(FailedIP);
  end
  else
  begin
    SetVpnStatusText('VPN: связь с ' + FailedIP + ' потеряна');
    SetConnectedServerIP(''); // сама VPN-сессия может остаться висеть — это лишь снимает отметку в программе
    FSstpInUse := False;
  end;
end;

// Добавляет замер пинга (текст из ExtractPingMs: число, "<1" или "-") в
// историю графика и перерисовывает его
procedure TForm1.AddPingSample(const PingText: string);
const
  PingHistoryMax = 100; // при замере раз в 3 секунды — последние 5 минут
begin
  if PingText = '<1' then
    FPingHistory.Add(0)
  else
    FPingHistory.Add(StrToIntDef(PingText, -1));
  while FPingHistory.Count > PingHistoryMax do
    FPingHistory.Delete(0);
  FPingGraph.Invalidate;
end;

// Смешивает два цвета: Ratio = 0 — чистый A, 1 — чистый B. Нужен, чтобы
// сетка и рамка графика были «чуть светлее фона» в любой теме оформления.
function MixColors(A, B: TColor; Ratio: Double): TColor;
var
  RA, RB: Cardinal;
begin
  RA := ColorToRGB(A);
  RB := ColorToRGB(B);
  Result := RGB(
    Round(GetRValue(RA) + (GetRValue(RB) - GetRValue(RA)) * Ratio),
    Round(GetGValue(RA) + (GetGValue(RB) - GetGValue(RA)) * Ratio),
    Round(GetBValue(RA) + (GetBValue(RB) - GetBValue(RA)) * Ratio));
end;

// Цвет замера по качеству связи: зелёный — хорошо, жёлтый — терпимо,
// красный — плохо. Пороги подобраны для VPN-серверов в Азии/Европе.
function PingQualityColor(Ms: Integer): TColor;
begin
  if Ms < 0 then
    Result := RGB(220, 60, 60)        // нет ответа
  else if Ms < 150 then
    Result := RGB(70, 190, 110)       // хорошо
  else if Ms < 300 then
    Result := RGB(230, 180, 60)       // терпимо
  else
    Result := RGB(235, 110, 60);      // плохо
end;

// График пинга: слева — крупно текущее значение (цветом по качеству) и
// сводка, справа — столбики замеров (новые справа), высота — пинг, цвет —
// качество; потерянный ответ — красный столбик во всю высоту.
procedure TForm1.PingGraphPaint(Sender: TObject);
const
  InfoWidth = 150; // ширина левой колонки с цифрами
  Gap = 1;         // промежуток между столбиками, пикселей
  QualityLines: array[0..1] of Integer = (150, 300); // границы цветов в PingQualityColor
var
  C: TCanvas;
  R, Info, Plot, Bar: TRect;
  BgColor, TextColor, DimColor, GridColor: TColor;
  i, V, MaxV, Sum, Count, Lost, Last, Avg, ScaleV, LineY: Integer;
  BarW: Double;
  TargetLabel, BigText, Summary: string;
begin
  C := FPingGraph.Canvas;
  R := FPingGraph.ClientRect;

  BgColor := StyleServices.GetSystemColor(clWindow);
  TextColor := StyleServices.GetSystemColor(clWindowText);
  DimColor := MixColors(BgColor, TextColor, 0.55);
  GridColor := MixColors(BgColor, TextColor, 0.15);

  C.Brush.Style := bsSolid;
  C.Brush.Color := BgColor;
  C.Pen.Color := GridColor;
  C.Pen.Width := 1;
  C.Rectangle(R);
  C.Font.Assign(Self.Font);

  Info := Rect(R.Left + 8, R.Top + 3, R.Left + InfoWidth, R.Bottom - 3);
  // Сверху над столбиками — строка под подпись шкалы, чтобы высокие
  // столбики не наезжали на неё
  C.Font.Size := 8;
  Plot := Rect(Info.Right + 8, R.Top + 4 + C.TextHeight('Ag'), R.Right - 6, R.Bottom - 6);

  // --- Левая колонка: что пингуем, текущее значение, сводка
  if FPingGraphIP = '' then
    TargetLabel := 'Пинг'
  else if FPingGraphIP = FConnectedServerIP then
    TargetLabel := 'Пинг через VPN'
  else
    TargetLabel := 'Пинг интернета';

  MaxV := 0;
  Sum := 0;
  Count := 0;
  Lost := 0;
  for i := 0 to FPingHistory.Count - 1 do
  begin
    V := FPingHistory[i];
    if V < 0 then
      Inc(Lost)
    else
    begin
      Inc(Sum, V);
      Inc(Count);
      if V > MaxV then MaxV := V;
    end;
  end;

  C.Brush.Style := bsClear;
  C.Font.Size := 8;
  C.Font.Style := [];
  C.Font.Color := DimColor;
  C.TextOut(Info.Left, Info.Top, TargetLabel);

  if FPingHistory.Count = 0 then
  begin
    C.Font.Size := 14;
    C.Font.Style := [fsBold];
    C.TextOut(Info.Left, Info.Top + 14, '...');
    Exit;
  end;

  Last := FPingHistory[FPingHistory.Count - 1];
  if Last < 0 then
    BigText := 'нет ответа'
  else
    BigText := IntToStr(Last) + ' мс';
  C.Font.Size := 14;
  C.Font.Style := [fsBold];
  C.Font.Color := PingQualityColor(Last);
  C.TextOut(Info.Left, Info.Top + 13, BigText);

  if Count > 0 then
    Avg := Round(Sum / Count)
  else
    Avg := -1;
  if Avg >= 0 then
    Summary := Format('ср. %d   потери %d%%', [Avg, Round(Lost * 100 / FPingHistory.Count)])
  else
    Summary := Format('потери %d%%', [Round(Lost * 100 / FPingHistory.Count)]);
  C.Font.Size := 8;
  C.Font.Style := [];
  C.Font.Color := DimColor;
  C.TextOut(Info.Left, Info.Bottom - C.TextHeight('Ag'), Summary);

  // Подсказка с адресом — сам адрес в колонке не помещается красиво
  FPingGraph.Hint := Format('%s: %s, замер раз в %d с (адрес без VPN и интервал — в «Настройках»)',
    [TargetLabel, FPingGraphIP, FPingGraphSeconds]);

  if (Plot.Width < 20) or (Plot.Height < 10) then Exit;

  // --- Шкала: «круглый» верх с запасом, не меньше 100 мс, чтобы обычные
  // колебания в 5–10 мс не выглядели как скачки до потолка
  ScaleV := ((Round(MaxV * 1.15) div 100) + 1) * 100;
  if ScaleV < 100 then ScaleV := 100;

  // Опорные линии 150 и 300 мс (границы цветов), если они в пределах шкалы,
  // и подпись верхнего значения шкалы
  C.Pen.Style := psDot;
  C.Pen.Color := GridColor;
  for i := 0 to High(QualityLines) do
  begin
    V := QualityLines[i];
    if V < ScaleV then
    begin
      LineY := Plot.Bottom - Round(V / ScaleV * Plot.Height);
      C.MoveTo(Plot.Left, LineY);
      C.LineTo(Plot.Right, LineY);
    end;
  end;
  C.Pen.Style := psSolid;
  C.Font.Color := DimColor;
  C.TextOut(Plot.Right - C.TextWidth(IntToStr(ScaleV) + ' мс'), R.Top + 2,
    IntToStr(ScaleV) + ' мс');

  // --- Столбики: все накопленные замеры растянуты на всю ширину
  BarW := Plot.Width / FPingHistory.Count;
  C.Pen.Style := psClear;
  for i := 0 to FPingHistory.Count - 1 do
  begin
    V := FPingHistory[i];
    Bar.Left := Plot.Left + Round(i * BarW);
    Bar.Right := Plot.Left + Round((i + 1) * BarW);
    if Bar.Right - Bar.Left > 3 then
      Dec(Bar.Right, Gap); // промежуток только если столбики не совсем тонкие
    if Bar.Right <= Bar.Left then
      Bar.Right := Bar.Left + 1;
    Bar.Bottom := Plot.Bottom;
    if V < 0 then
    begin
      // Потеря — во всю высоту, но приглушённо, чтобы не забивала остальное
      Bar.Top := Plot.Top;
      C.Brush.Color := MixColors(BgColor, PingQualityColor(-1), 0.6);
    end
    else
    begin
      if V > ScaleV then V := ScaleV;
      Bar.Top := Plot.Bottom - Round(V / ScaleV * Plot.Height);
      if Plot.Bottom - Bar.Top < 2 then
        Bar.Top := Plot.Bottom - 2; // даже пинг около 0 мс виден как полоска
      C.Brush.Color := PingQualityColor(V);
    end;
    C.Brush.Style := bsSolid;
    C.FillRect(Bar);
  end;
  C.Pen.Style := psSolid;
end;

// Настраивает таймер замеров для графика по текущим настройкам. График
// работает всегда: пока VPN подключён — пинг до его сервера, иначе — до
// адреса из настроек (по нему видно качество самого интернета).
procedure TForm1.ApplyPingGraphTimer;
begin
  FPingGraphTimer.Interval := FPingGraphSeconds * 1000;
  FPingGraphTimer.Enabled := True;
  FPingGraph.Hint := Format('Пинг раз в %d с: до сервера VPN, пока он подключён, иначе до %s ' +
    '(адрес и интервал — в «Настройках»)', [FPingGraphSeconds, FPingGraphHost]);
  PingGraphTimerTick(nil); // первый замер — сразу, не дожидаясь интервала
end;

procedure TForm1.PingGraphTimerTick(Sender: TObject);
var
  Target: string;
begin
  // Медленный ответ (таймаут до 2 с) не должен копить параллельные ping.exe
  if FPingGraphBusy then Exit;

  if FConnectedServerIP <> '' then
    Target := FConnectedServerIP
  else
    Target := FPingGraphHost;
  if Target = '' then Exit;

  FPingGraphBusy := True;
  TGraphPingThread.Create(Self, Target);
end;

procedure TForm1.HandleGraphPing(const Target, PingText: string);
begin
  FPingGraphBusy := False;

  // Цель сменилась (подключились к VPN или отключились) — начинаем график заново
  if Target <> FPingGraphIP then
  begin
    FPingHistory.Clear;
    FPingGraphIP := Target;
  end;
  AddPingSample(PingText);
end;

procedure TForm1.PingTimerTimer(Sender: TObject);
begin
  if FConnectedServerIP = '' then Exit;
  TConnectionMonitorThread.Create(Self, FConnectedServerIP, FConnectionGeneration, FSstpInUse);
end;

procedure TForm1.MenuDisconnectSoftEtherClick(Sender: TObject);
begin
  // Пункт меню отключает то подключение, которое сейчас используется
  if FSstpInUse then
  begin
    TSstpThread.Create(Self, ssaDisconnect, '', '');
    Exit;
  end;

  if not EnsureElevatedForSoftEther then Exit;

  if FVpnCmdPath = '' then
    FVpnCmdPath := LocateVpnCmd;
  if FVpnCmdPath = '' then Exit;

  FreeAndNil(FCascadeAttemptIPs); // ручное отключение останавливает и каскад перебора, если он шёл
  TSoftEtherThread.Create(Self, seaDisconnect, '', 0);
end;

procedure TForm1.NetHTTPClient1ValidateServerCertificate(const Sender: TObject;
  const ARequest: TURLRequest; const Certificate: TCertificate;
  var Accepted: Boolean);
begin
  Accepted := True;
end;

// Сохраняет FMasterList (полный список, независимо от текущих фильтров) —
// а не содержимое таблицы, которое может быть отфильтрованным подмножеством
procedure TForm1.SaveListToFile;
begin
  try
    FMasterList.SaveToFile(ExtractFilePath(ParamStr(0)) + 'servers.txt');
  except
    // Не критично, если не удалось сохранить — при следующем успешном
    // обновлении список на диске всё равно перезапишется
  end;
end;

{ TUpdateThread }

constructor TUpdateThread.Create(AForm: TForm1; AIsAuto: Boolean);
begin
  FForm := AForm;
  FIsAuto := AIsAuto;
  FTempServers := TStringList.Create;
  FTempOvpn := TDictionary<string, string>.Create;
  FTempHostNames := TDictionary<string, string>.Create;
  FTempProtocols := TDictionary<string, Integer>.Create;
  FPageServers := TStringList.Create;
  FPageHostNames := TDictionary<string, string>.Create;
  FSuccess := False;
  inherited Create(False);
  FreeOnTerminate := True;
end;

destructor TUpdateThread.Destroy;
begin
  FTempServers.Free;
  FTempOvpn.Free;
  FTempHostNames.Free;
  FTempProtocols.Free;
  FPageServers.Free;
  FPageHostNames.Free;
  inherited;
end;

procedure TUpdateThread.Execute;
var
  Client: TNetHTTPClient;
  CSVData, OVPN, PortStr, Country, PingStr, SpeedStr: string;
  Protocol, ProtoRaw, LineTrim: string;
  RemoteParts: TArray<string>;
  Lines, Columns, OVPNLines: TStringList;
  i, j: Integer;
  SpeedBps, SpeedTenths: Int64;
  FoundRemote: Boolean;
  ApiIPs: TDictionary<string, Boolean>;
  PageIP, PageHost: string;
begin
  Client := TNetHTTPClient.Create(nil);
  Lines := TStringList.Create;
  Columns := TStringList.Create;
  OVPNLines := TStringList.Create;
  Columns.StrictDelimiter := True;
  Columns.Delimiter := ',';
  try
    try
      Client.UserAgent := 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/115.0.0.0 Safari/537.36';
      CSVData := Client.Get('https://www.vpngate.net/api/iphone/').ContentAsString();
      FSuccess := True;
    except
      on E: Exception do
      begin
        FErrorMessage := E.Message;
        FSuccess := False;
      end;
    end;

    // Страница со сведениями о протоколах — необязательная: если не
    // загрузилась или формат поменялся, список всё равно обновится, а
    // пометки протоколов останутся от прошлого раза
    if FSuccess then
    begin
      try
        FProtocolsLoaded := ParseVpnGatePageProtocols(
          Client.Get(VpnGatePageUrl).ContentAsString(TEncoding.UTF8), FTempProtocols,
          FPageServers, FPageHostNames) > 0;
      except
        FProtocolsLoaded := False;
      end;
    end;

    if FSuccess then
    begin
      Lines.Text := CSVData;
      for i := 0 to Lines.Count - 1 do
      begin
        if (Trim(Lines[i]) = '') or (Lines[i][1] = '*') then Continue;
        Columns.DelimitedText := Lines[i];
        if (Columns.Count > 1) and (Columns[1] = 'IP') then Continue;

        if Columns.Count > 14 then
        begin
          PortStr := '443';
          Country := 'Unknown';
          if Columns.Count > 5 then
            Country := Columns[5]; // Название страны

          // Пинг (мс) — колонка 3 исходного CSV VPN Gate
          PingStr := '-';
          if (Columns.Count > 3) and (Trim(Columns[3]) <> '') then
            PingStr := Trim(Columns[3]);

          // Скорость (колонка 4, бит/с) — переводим в Мбит/с (десятые доли).
          // Точка как разделитель дробной части задаётся вручную, без
          // FormatFloat: он берёт разделитель из региональных настроек
          // Windows, и на русской локали это запятая — а запятая внутри
          // значения ломает разбор CSV-строки FTempServers ниже и сдвигает
          // все последующие поля (Пинг/Скорость/Протокол/Статус).
          SpeedStr := '-';
          if Columns.Count > 4 then
          begin
            SpeedBps := StrToInt64Def(Trim(Columns[4]), 0);
            if SpeedBps > 0 then
            begin
              SpeedTenths := Round(SpeedBps / 100000);
              SpeedStr := IntToStr(SpeedTenths div 10) + '.' + IntToStr(SpeedTenths mod 10);
            end;
          end;

          // По умолчанию OpenVPN использует UDP, если явно не указано иное —
          // это значение подменяется ниже, если конфиг сервера говорит другое
          Protocol := 'UDP';

          OVPN := '';
          FoundRemote := False;
          try
            OVPN := TNetEncoding.Base64.Decode(Columns[14]);
            OVPNLines.Text := OVPN;

            // Директива "proto" может стоять как до, так и после "remote",
            // поэтому дочитываем файл целиком, а не выходим по первой строке
            for j := 0 to OVPNLines.Count - 1 do
            begin
              LineTrim := Trim(OVPNLines[j]);

              // Отдельная директива "proto tcp-client" / "proto udp" и т.п.
              if Pos('proto ', LineTrim) = 1 then
              begin
                ProtoRaw := LowerCase(Trim(Copy(LineTrim, 7, MaxInt)));
                if Pos('tcp', ProtoRaw) = 1 then
                  Protocol := 'TCP'
                else if Pos('udp', ProtoRaw) = 1 then
                  Protocol := 'UDP';
              end;

              // Берём порт (и протокол, если он указан прямо тут) из первой
              // строки "remote" — конфиг может перечислять несколько
              if (not FoundRemote) and (Pos('remote ', LineTrim) = 1) then
              begin
                // Формат строки: "remote <ip> <порт> [proto]"
                RemoteParts := Trim(Copy(LineTrim, 8, MaxInt)).Split([' ']);
                if Length(RemoteParts) >= 2 then
                  PortStr := Trim(RemoteParts[1]);
                if Length(RemoteParts) >= 3 then
                begin
                  ProtoRaw := LowerCase(Trim(RemoteParts[2]));
                  if Pos('tcp', ProtoRaw) = 1 then
                    Protocol := 'TCP'
                  else if Pos('udp', ProtoRaw) = 1 then
                    Protocol := 'UDP';
                end;
                FoundRemote := True;
              end;
            end;
          except
          end;

          // Сохраняем во временный список: IP, Порт, Страна, Пинг, Скорость, Протокол, Статус
          FTempServers.Add(Columns[1] + ',' + PortStr + ',' + Country + ',' +
            PingStr + ',' + SpeedStr + ',' + Protocol + ',Ожидание');

          // Сохраняем декодированный OpenVPN-конфиг для последующего экспорта в .ovpn
          if (OVPN <> '') and (Trim(Columns[1]) <> '') then
            FTempOvpn.AddOrSetValue(Columns[1], OVPN);

          // Колонка 0 (HostName) — короткое имя вида "public-vpn-227"; полное
          // имя в DNS VPN Gate — с суффиксом .opengw.net. На него (а не на
          // IP) выписан сертификат сервера, и без него SSTP не подключится.
          if (Trim(Columns[0]) <> '') and (Trim(Columns[1]) <> '') then
            FTempHostNames.AddOrSetValue(Columns[1], Trim(Columns[0]) + VpnGateDomainSuffix);
        end;
      end;
    end;
    // Серверы со страницы, которых нет в выдаче API (там только серверы с
    // OpenVPN), — дописываем к списку: к ним можно подключиться через SoftEther
    if FSuccess and FProtocolsLoaded then
    begin
      ApiIPs := TDictionary<string, Boolean>.Create;
      try
        for i := 0 to FTempServers.Count - 1 do
          ApiIPs.AddOrSetValue(Copy(FTempServers[i], 1, Pos(',', FTempServers[i]) - 1), True);
        for i := 0 to FPageServers.Count - 1 do
        begin
          PageIP := Copy(FPageServers[i], 1, Pos(',', FPageServers[i]) - 1);
          if not ApiIPs.ContainsKey(PageIP) then
          begin
            FTempServers.Add(FPageServers[i]);
            if FPageHostNames.TryGetValue(PageIP, PageHost) then
              FTempHostNames.AddOrSetValue(PageIP, PageHost);
          end;
        end;
      finally
        ApiIPs.Free;
      end;
    end;
  finally
    Client.Free;
    Lines.Free;
    Columns.Free;
    OVPNLines.Free;
  end;

  // Безопасно передаем данные в главный поток для отрисовки (выполняется всегда,
  // в том числе при ошибке загрузки, чтобы скрыть прогресс-бар и показать причину)
  Synchronize(UpdateUI);
end;

procedure TUpdateThread.UpdateUI;
var
  UpdatedText: string;
  Pair: TPair<string, string>;
  ProtoPair: TPair<string, Integer>;
begin
  // Возвращаем кнопку и убираем бегущую полосу (если параллельно идёт
  // проверка серверов — полоса вернётся к её прогрессу)
  FForm.ProgressBar1.Visible := False;
  FForm.ProgressBar1.Style := pbstNormal;
  FForm.Button1.Enabled := True;
  if FSuccess then
    FForm.LblProgress.Caption := Format('Список обновлён: %d серверов', [FTempServers.Count])
  else
    FForm.LblProgress.Caption := 'Не удалось загрузить список серверов';
  FForm.UpdateCheckProgress;

  if not FSuccess then
  begin
    // При автообновлении по таймеру всплывающее окно не показываем — оно
    // будет мешать, если программа в этот момент свёрнута в трей или просто
    // работает в фоне; следующая попытка всё равно произойдёт по таймеру
    if not FIsAuto then
      ShowMessage('Ошибка скачивания: ' + FErrorMessage);
    Exit;
  end;

  // Список действительно загрузился — теперь можно сбросить старый фильтр
  // «Оставить только рабочие»: у всех свежих серверов статус ещё "Ожидание",
  // и показывать сразу пустую таблицу в этом фильтре было бы странно.
  // Фильтр по стране и «Только избранное» — не связаны со статусом проверки,
  // их не трогаем (PopulateCountryCombo сам сбросит страну, если она вдруг
  // пропала из нового списка).
  FForm.FShowingWorkingOnly := False;
  FForm.Button3.Caption := 'Оставить только рабочие';

  // Выдача VPN Gate каждый раз — лишь ~100 серверов из большого пула, и
  // набор постоянно меняется. Поэтому свежий список не заменяет прежний, а
  // объединяется с ним (см. MergeFreshServers): серверы из прошлых
  // обновлений хранятся, пока не пропадут из выдачи дольше заданного срока.
  // .ovpn-конфиги, имена хостов и протоколы тоже дополняются, а не заменяются.
  for Pair in FTempOvpn do
    FForm.FOvpnConfigs.AddOrSetValue(Pair.Key, Pair.Value);
  for Pair in FTempHostNames do
    FForm.FHostNames.AddOrSetValue(Pair.Key, Pair.Value);
  if FProtocolsLoaded then
    for ProtoPair in FTempProtocols do
      FForm.FServerProtocols.AddOrSetValue(ProtoPair.Key, ProtoPair.Value);

  FForm.MergeFreshServers(FTempServers);
  FForm.SaveHostNames;
  FForm.SaveServerProtocols;

  // Свежий список ещё не отсортирован — сбрасываем стрелку в шапке таблицы
  FForm.FSortColumn := -1;

  FForm.PopulateCountryCombo;
  FForm.RebuildGridFromMaster; // сама вызывает UpdateSortHeaders/UpdateStats

  FForm.SaveListToFile;

  FForm.LblProgress.Caption := Format('Список обновлён: получено %d, всего %d',
    [FTempServers.Count, FForm.FMasterList.Count]);

  // Отмечаем момент успешного обновления — и на экране, и на диске, чтобы
  // при следующем запуске программы было видно, насколько свежий список
  UpdatedText := FormatDateTime('dd.mm.yyyy hh:nn', Now);
  if FForm.StatusBar1.Panels.Count > 3 then
    FForm.StatusBar1.Panels[3].Text := 'Обновлено: ' + UpdatedText;
  try
    TFile.WriteAllText(ExtractFilePath(ParamStr(0)) + ServersUpdatedFile, UpdatedText);
  except
    // Не критично, если не удалось сохранить — статус-бар всё равно покажет актуальную дату
  end;
end;

end.
