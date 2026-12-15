function [tf, why] = available(opts)
%CELLDB.AVAILABLE True when the lab database client (the labclient package) can be used here.
%   tf = celldb.available()
%   [tf, why] = celldb.available()          % WHY: plain text saying why not (for a tooltip), "" when true
%   tf = celldb.available(Refresh = true)   % look again (tests)
%   tf = celldb.available(Refresh = true, Folder = f)   % look for the client in F instead (tests: a missing submodule)
%
% The curation app records its work in the lab database through the client
% every lab program on a computer shares (one setup, one password, one
% sender per computer). The client is the submodule
% external/CarasLabDB-client of this repository, loaded by useLabClient. This
% package, celldb, is the only code here that uses it, and this function the
% only one that decides whether it can: everything else in celldb does nothing
% when it says false. The first answer also registers this program's tool name
% (celldb.toolName) with the client's sender.
%
% The client needs MATLAB R2024b or later with the Database Toolbox; on less,
% or with the submodule missing, WHY says so. The environment variable
% CELLDB_NO_CLIENT=1 makes the answer false whatever is installed
% (tools\Run-Tests.ps1 -WithoutClient), so a run can prove nothing here needs
% the client.
%
% Never an error: a client that is missing or unusable is "false".
%
% Without the client nothing is lost: every curation record still writes its
% provenance sidecar beside the curation files (celldb.recordCuration), and
% celldb.backfill puts those records in the outbox once the client is here.
%
% See also CELLDB.RECORDCURATION, CELLDB.BACKFILL, CELLDB.CAPTURING, CELLDB.TOOLNAME.

arguments
    opts.Refresh (1,1) logical = false
    opts.Folder (1,1) string = ""
end

persistent found reason

if opts.Refresh
    found = [];
    reason = "";
end

if string(getenv("CELLDB_NO_CLIENT")) == "1"
    tf = false;
    why = "The lab database client is switched off by the environment variable CELLDB_NO_CLIENT=1.";
    return
end

if ~isempty(found)
    tf = found;
    why = reason;
    return
end

tf = false;
why = "";

try
    folder = opts.Folder;
    if folder == ""
        folder = fullfile(fileparts(fileparts(fileparts(mfilename("fullpath")))), "external", "CarasLabDB-client");
    end
    if isfile(fullfile(folder, "useLabClient.m"))
        addpath(folder);                      % never genpath: useLabClient puts the right folder on the path
        [tf, why] = useLabClient(10);
        why = string(why);
        if tf
            labclient.Sync.registerTool(celldb.toolName());
        end
    else
        why = "The lab database client is missing: run git submodule update --init.";
    end
catch ME
    tf = false;
    why = "The lab database client could not be used: " + string(ME.message);
end

found = tf;
reason = why;

end
