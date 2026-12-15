classdef tCelldbMissing < matlab.unittest.TestCase
%tCelldbMissing  A missing submodule only turns recording off, with a sentence that says what to do.
%
%   The client is the submodule external/CarasLabDB-client. Pointed at a folder that does not hold it,
%   celldb.available is false with the one sentence, nothing else here raises an error, and the
%   provenance record of a completed source is still written beside its files. Needs no client.
%
%   Run: pwsh -File tools\Run-Tests.ps1 tCelldbMissing

    methods (TestClassSetup)
        function paths(tc)
            here = fileparts(mfilename('fullpath'));
            tc.applyFixture(matlab.unittest.fixtures.PathFixture(fullfile(here, 'fixtures')));
            tc.applyFixture(matlab.unittest.fixtures.PathFixture(fullfile(fileparts(here), 'customizations')));
        end
    end

    methods (TestMethodSetup)
        function lookElsewhere(tc)
            tc.applyFixture(matlab.unittest.fixtures.EnvironmentVariableFixture('CELLDB_NO_CLIENT', ''));
            gone = string(tempname);
            [ok, why] = celldb.available(Refresh = true, Folder = gone);
            tc.addTeardown(@() celldb.available(Refresh = true));
            tc.assertFalse(ok);
            tc.assertSubstring(why, "git submodule update --init");
        end
    end

    methods (Test)
        function recordingIsOffAndNothingRaises(tc)
            tc.verifyFalse(celldb.available());
            tc.verifyFalse(celldb.capturing());
            tc.verifySubstring(celldb.statusText(), "git submodule update --init");
            tc.verifyEqual(celldb.enqueue("no such file.json"), "off");
            tc.verifyFalse(celldb.subjectInfo("SUBJ-ID-9001").known);
            r = celldb.backfill();
            tc.verifyEqual(r.queued, 0);
            tc.verifyWarningFree(@() celldb.suspend());
        end

        function theProvenanceRecordIsStillWritten(tc)
            fallback = string(tempname);
            old = string(getenv("CELLDB_PROVENANCE_DIR"));
            setenv("CELLDB_PROVENANCE_DIR", char(fallback));
            tc.addTeardown(@() setenv("CELLDB_PROVENANCE_DIR", char(old)));
            tc.addTeardown(@() rmdirIf(fallback));
            top = string(tempname);
            mkdir(top);
            tc.addTeardown(@() rmdirIf(top));
            c = tCelldbRun.curate(fullfile(top, "ds"), BaseName = tCelldbRun.Section);
            tc.addTeardown(@() c.store.close());
            rec = celldb.recordCuration(c.store);
            tc.verifyTrue(rec.written);
            tc.verifyFalse(rec.queued);
            tc.verifyTrue(isfile(rec.file));
        end
    end
end

function rmdirIf(f)
if isfolder(f); rmdir(f, "s"); end
end
