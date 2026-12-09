function outputDir = water_staircase(port)
% WATER_STAIRCASE Read/log at 1 Hz; 40:10:80 C, 120 s stable per stage.
% Run: water_staircase("COM18"). This sends RUN and starts actual heating.
% No PING is sent. Requires the new firmware with no host watchdog.
% Run water_staircase("selftest") for offline parsing/stability checks.
if nargin < 1, port = "COM18"; end
if strcmpi(port,"selftest")
    selftest(); outputDir = ""; return;
end
targets = 50:10:80;
stableSeconds = 120;
toleranceC = 0.2;
slopeLimit = 0.1; % C/minute
stageTimeout = 7200; % two hours including stabilization
outputDir = fullfile(fileparts(mfilename('fullpath')), 'logs', ...
    char(datetime('now','Format','yyyyMMdd_HHmmss_SSS')));
mkdir(outputDir);
sp = serialport(port,115200,'Timeout',0.25);
configureTerminator(sp,"LF");
% Install cleanup immediately: STOP is essential since there is no watchdog.
guard = onCleanup(@() stopBoard(sp));
flush(sp);
writeline(sp,"STOP");
waitReport(sp,@(s) s.E==0 && s.U==0 && s.H==0 && s.R==0 && s.S=="D",10);
raw = fopen(fullfile(outputDir,'samples_1Hz.csv'),'w','n','UTF-8');
if raw<0, error('Cannot create samples file'); end
rawGuard=onCleanup(@() fclose(raw));
summary = fopen(fullfile(outputDir,'summary.csv'),'w','n','UTF-8');
if summary<0, error('Cannot create summary file'); end
sumGuard=onCleanup(@() fclose(summary));
fprintf(raw,'time,elapsed_s,target_C,temperature_C,ceramic_PWM_percent,relay_window_percent,relay_on,enabled,state,fault,sequence,stable_elapsed_s\n');
fprintf(summary,'target_C,stable_seconds,mean_C,min_C,max_C,slope_C_per_min,mean_ceramic_PWM_percent,mean_relay_window_percent\n');
clock = tic;
fprintf('Logging: %s\n',outputDir);
monitorFig=figure('Name','Water temperature monitor','NumberTitle','off', ...
    'Color',[0.96 0.97 0.98],'Position',[160 120 900 560]);
layout=tiledlayout(monitorFig,2,1,'TileSpacing','compact','Padding','compact');
ax=nexttile(layout); hold(ax,'on'); grid(ax,'on');
xlabel(ax,'Elapsed time (min)'); ylabel(ax,'Temperature (°C)');
title(ax,'Setpoint and live temperature');
hTemp=plot(ax,NaN,NaN,'LineWidth',1.8,'Color',[0.05 0.48 0.62]);
hTarget=plot(ax,NaN,NaN,'--','LineWidth',1.4,'Color',[0.85 0.38 0.16]);
legend(ax,[hTemp hTarget],{'Temperature','Setpoint'},'Location','best');
axInfo=nexttile(layout); axis(axInfo,'off');
hInfo=text(axInfo,0.02,0.92,'Connecting to FPGA...','Units','normalized', ...
    'FontName','Consolas','FontSize',13,'VerticalAlignment','top','Interpreter','none');
liveTime=[]; liveTemp=[]; liveTarget=[];
for target = targets
    writeline(sp,sprintf('%.3f',target));
    waitReport(sp,@(s) abs(s.SP-target)<0.0005,5);
    writeline(sp,"RUN");
    waitReport(sp,@(s) s.E==1 && s.S=="R" && abs(s.SP-target)<0.0005,5);
    stageStart = toc(clock); lastRx = stageStart; nextSample = stageStart+1;
    previousQ = NaN; latest = []; points = zeros(0,4);
    holdStarted = NaN; holdSeconds = 0; % Advance after 120 continuous stable seconds; no extra hold.
    fprintf('Target %.1f C: waiting for %d continuous stable seconds, then %d s hold\n',target,stableSeconds,holdSeconds);
    while true
        now = toc(clock);
        if now-stageStart>stageTimeout
            error('Stage %.1f C timed out; no automatic skipping.',target);
        end
        % Consume every report for immediate fault checks; save latest at 1 Hz.
        while sp.NumBytesAvailable>0
            s = parseReport(strtrim(readline(sp)));
            if isempty(s), continue; end
            now=toc(clock);
            if s.F~=0, error('FPGA fault F=%d at T=%.3f C',s.F,s.T); end
            if s.E~=1 || s.S~="R", error('FPGA unexpectedly stopped'); end
            if abs(s.SP-target)>0.0005, error('Setpoint changed externally'); end
            if ~isnan(previousQ)
                if s.Q==previousQ, continue; end % duplicates are not fresh
                if mod(s.Q-previousQ,65536)~=1, points=zeros(0,4); end
            end
            previousQ=s.Q; latest=s; lastRx=now;
        end
        now=toc(clock);
        if now-lastRx>2, error('No fresh telemetry for 2 seconds'); end
        if now>=nextSample
            nextSample=now+1; % do not manufacture missed samples
            if isempty(latest) || now-lastRx>1.2
                points=zeros(0,4); pause(0.02); continue;
            end
            if ~isempty(points) && now-points(end,1)>1.5, points=zeros(0,4); end
            points=updatePoints(points,now,latest,target,toleranceC,stableSeconds);
            [stable,slope,elapsed]=isStable(points,stableSeconds,slopeLimit);
            if stable
                if isnan(holdStarted), holdStarted=now; end
                holdElapsed=now-holdStarted;
            else
                holdStarted=NaN; holdElapsed=0;
            end
            stamp=char(datetime('now','Format','yyyy-MM-dd HH:mm:ss.SSS'));
            fprintf(raw,'%s,%.3f,%.3f,%.3f,%.1f,%.1f,%d,%d,%s,%d,%d,%.3f\n', ...
                stamp,now,target,latest.T,-latest.U,latest.H,latest.R, ...
                latest.E,latest.S,latest.F,latest.Q,elapsed);
            fseek(raw,0,'cof'); % flush buffered writes without replacing the handle
            fprintf('SP=%.1f T=%.3f Hbridge=%.1f%% relay=%.1f%% stable=%.0fs\n', ...
                target,latest.T,-latest.U,latest.H,elapsed);
            liveTime(end+1)=now/60; liveTemp(end+1)=latest.T; liveTarget(end+1)=target; %#ok<AGROW>
            set(hTemp,'XData',liveTime,'YData',liveTemp);
            set(hTarget,'XData',liveTime,'YData',liveTarget);
            set(hInfo,'String',sprintf(['PORT  %s\nTARGET  %.3f °C\nLIVE  %.3f °C\n' ...
                'ERROR  %+.3f °C\nBRIDGE  %.1f %%\nRELAY WINDOW  %.1f %%  (R=%d)\n' ...
                'STABLE  %.0f / %d s\nHOLD  %.0f / %d s\nSTAGE  %d / %d\nSTATE  %s  F=%d  E=%d\n' ...
                'LOG  %s'],char(port),target,latest.T,target-latest.T, ...
                -latest.U,latest.H,latest.R,elapsed,stableSeconds,holdElapsed,holdSeconds, ...
                find(targets==target,1),numel(targets),char(latest.S), ...
                latest.F,latest.E,outputDir));
            title(ax,sprintf('Target %.1f °C | live %.3f °C',target,latest.T));
            drawnow limitrate;
            if stable && holdElapsed >= holdSeconds
                fprintf(summary,'%.1f,%.3f,%.6f,%.6f,%.6f,%.6f,%.3f,%.3f\n', ...
                    target,elapsed,mean(points(:,2)),min(points(:,2)), ...
                    max(points(:,2)),slope,mean(points(:,3)),mean(points(:,4)));
                fprintf('Target %.1f C completed\n',target);
                break;
            end
        end
        pause(0.02);
    end
end
fprintf('All stages completed. Sending STOP.\n');
clear guard rawGuard sumGuard;
end

function s=parseReport(line)
pattern='^T=([+-]\d+\.\d{3})C,SP=([+-]\d+\.\d{3})C,U=([+-]\d+\.\d)%,S=([WDRF]),F=(\d),H=(\d+\.\d)%,R=([01]),E=([01]),Q=(\d+)$';
t=regexp(char(line),pattern,'tokens','once');
s=[];
if isempty(t), return; end
s=struct('T',str2double(t{1}),'SP',str2double(t{2}),'U',str2double(t{3}), ...
    'S',string(t{4}),'F',str2double(t{5}),'H',str2double(t{6}), ...
    'R',str2double(t{7}),'E',str2double(t{8}),'Q',str2double(t{9}));
if s.U < -100 || s.U>0 || s.H>100 || s.Q>65535
    error('Unexpected telemetry range');
end
end

function s=waitReport(sp,predicate,timeout)
timer=tic;
while toc(timer)<timeout
    if sp.NumBytesAvailable>0
        s=parseReport(strtrim(readline(sp)));
        if isempty(s), continue; end
        if s.F~=0, error('FPGA fault F=%d; inspect and reset KEY1',s.F); end
        if predicate(s), return; end
    else
        pause(0.02);
    end
end
error('FPGA acknowledgement timed out');
end

function points=updatePoints(points,now,s,target,tolerance,seconds)
if abs(s.T-target)>tolerance
    points=zeros(0,4); return;
end
points(end+1,:)=[now,s.T,-s.U,s.H];
% Retain a sample at or before the window boundary for the full requested stability interval.
while size(points,1)>1 && points(2,1)<=now-seconds
    points(1,:)=[];
end
end

function [stable,slope,elapsed]=isStable(points,seconds,slopeLimit)
stable=false; slope=NaN; elapsed=0;
if size(points,1)<2, return; end
elapsed=points(end,1)-points(1,1);
if elapsed<seconds, return; end
fit=polyfit(points(:,1)-points(1,1),points(:,2),1);
slope=60*fit(1);
stable=abs(slope)<=slopeLimit;
end

function stopBoard(sp)
try
    % Repeated STOP and fresh acknowledgement; no watchdog fallback exists.
    flush(sp,'input');
    timer=tic; sent=-1; confirmed=false;
    while toc(timer)<3
        if toc(timer)-sent>=0.5, writeline(sp,"STOP"); sent=toc(timer); end
        if sp.NumBytesAvailable>0
            s=parseReport(strtrim(readline(sp)));
            if ~isempty(s) && s.E==0 && s.U==0 && s.H==0 && s.R==0
                confirmed=true; break;
            end
        else
            pause(0.02);
        end
    end
    if confirmed
        fprintf('Confirmed: both heaters OFF.\n');
    else
        warning('STOP not confirmed. No serial watchdog: use KEY1 or disconnect heater power.');
    end
catch err
    warning('water_staircase:StopFailed','STOP failed: %s. Use KEY1 or disconnect heater power.',err.message);
end
end

function selftest()
s=parseReport('T=+0040.000C,SP=+0040.000C,U=-100.0%,S=R,F=0,H=100.0%,R=1,E=1,Q=65535');
assert(s.T==40 && s.U==-100 && s.H==100 && s.Q==65535);
assert(isempty(parseReport('bad data')));
p=zeros(0,4);
for second=0:299, p=updatePoints(p,second,s,40,0.2,300); end
assert(~isStable(p,300,0.1));
p=updatePoints(p,300,s,40,0.2,300);
assert(isStable(p,300,0.1));
s.T=40.201; assert(isempty(updatePoints(p,301,s,40,0.2,300)));
p=[(0:300)',40+(0:300)'*0.002,zeros(301,2)];
assert(~isStable(p,300,0.1));
fprintf('MATLAB offline tests passed: parser, 100%% duty, 300s stability, excursion, drift.\n');
end
