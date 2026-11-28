classdef tCuratorThreshold < matlab.unittest.TestCase
    %tCuratorThreshold  CellCurator's Label by threshold window (curation.ThresholdDialog) on the
    %   synthetic dataset: the button opens it on the source on screen (one window; it closes with
    %   the Curator); every control has its own tooltip; Apply labels exactly the plan the window
    %   previews, as LabelSource "threshold", in ONE undo step, and never touches a person's label
    %   (only cells without a label) or an audit tile / blind label (all cells, replacing); a rule
    %   made on another source labels nothing; the histogram views and suggestions work.
    %
    %   Run on the hidden desktop: tools\Run-Tests.ps1 tCuratorThreshold

    properties
        Folder
    end

    methods (TestMethodSetup)
        function makeFixture(tc)
            fx = tc.applyFixture(matlab.unittest.fixtures.TemporaryFolderFixture);
            tc.Folder = makeSyntheticDataset(fullfile(fx.Folder, 'ds'));
        end
    end

    methods
        function app = openApp(tc)
            app = CellCurator('UseSettings', false, 'PrepareNext', false, 'Assist', false, ...
                'ConfirmAudit', false, 'WarmUp', false, 'Visible', 'off');
            tc.addTeardown(@() tCuratorThreshold.closeApp(app));
            app.openParent(tc.Folder, '', 'ECM1');
            app.waitForLayout();
            tCuratorThreshold.idle();
            tc.assertEqual(app.SourceKey, "ECM1", app.StatusText);
        end

        function d = openDialog(tc, app)
            b = findall(app.Figure, 'Tag', 'btn:threshold');
            tc.assertNumElements(b, 1);
            tc.verifyTrue(logical(b.Enable), 'the button is on with a writable source');
            d = app.openThresholdDialog();
            tc.assertTrue(isvalid(d));
            tc.assertTrue(d.Data.Ok, char(d.Data.Why));
        end
    end

    methods (Static)
        function closeApp(app)
            if ~isempty(app) && isvalid(app), delete(app); end
        end

        function idle()
            pause(0.4);
            drawnow;
        end

        function t = medianValue(d)
            v = d.Values(d.Plan.Change | d.Plan.Zone ~= "");
            v = sort(v(isfinite(v)));
            t = v(ceil(numel(v) / 2));
        end
    end

    methods (Test)
        function buttonOpensOneWindowOnTheSourceOnScreen(tc)
            app = tc.openApp();
            d = tc.openDialog(app);
            tc.verifyEqual(d.Data.Key, "ECM1");
            tc.verifyEqual(height(d.Data.T), app.Store.NumRows);
            tc.verifySubstring(d.Controls.Source.Text, 'ECM1');
            tc.verifyTrue(app.ThresholdDialog == d);
            tc.verifyTrue(app.openThresholdDialog() == d, 'a second press brings the same window');
            % every control of the window has its own tooltip
            h = findall(d.Figure);
            kinds = tTooltips.Interactive;
            n = 0;
            tips = strings(0, 1);
            for i = 1:numel(h)
                if ~any(class(h(i)) == kinds), continue; end
                t = strip(strjoin(string(h(i).Tooltip), " "));
                tc.verifyGreaterThan(strlength(t), 10, string(class(h(i))) + " " + string(h(i).Tag) + " has no tooltip");
                tips(end + 1) = t; %#ok<AGROW>
                n = n + 1;
            end
            tc.verifyGreaterThanOrEqual(n, 17, 'the window has its controls');
            tc.verifyEqual(numel(unique(tips)), numel(tips), 'no two controls share a tooltip');
            % Esc closes it; the Curator forgets it and keeps the rule for the next window
            d.setThresholds(0.123);
            d.handleKey('escape');
            tc.verifyFalse(isvalid(d));
            tc.verifyEmpty(app.ThresholdDialog);
            d = app.openThresholdDialog();
            tc.verifyEqual(d.Rule.Lo, 0.123, 'the rule is remembered');
            % closing the Curator closes it
            f = d.Figure;
            app.close();
            tc.verifyFalse(isvalid(f));
        end

        function applyLabelsOnlyUnlabeledCellsInOneUndoStep(tc)
            app = tc.openApp();
            st = app.Store;
            % a person's label first (a click on the first tile: the opposite of the page default)
            app.galleryClick(1, 'normal');
            mine = app.Page.Ids(1);
            myLabel = st.get('Label', mine);
            tc.assertEqual(st.get('LabelSource', mine), "human");
            d = tc.openDialog(app);
            d.setScore("rescore");
            t = tCuratorThreshold.medianValue(d);
            d.setThresholds(t);
            d.setZone("below", "Bad");
            d.setZone("above", "Good");
            d.setMode("unlabeled");
            P = d.Plan;
            tc.assertGreaterThan(P.Counts.Changes, 0);
            tc.verifyGreaterThanOrEqual(P.Counts.Labeled, 1, 'the person''s label is left');
            tc.verifySubstring(d.Controls.Apply.Text, CellCurator.fmtInt(P.Counts.Changes));
            before = st.T;
            r = d.apply();
            tc.verifyTrue(r.Applied, r.Message);
            tc.verifyEqual(r.Counts.Changes, P.Counts.Changes, 'Apply writes what the preview said');
            tc.verifyTrue(all(st.get('Label', P.Ids.Good) == "Good"));
            tc.verifyTrue(all(st.get('Label', P.Ids.Bad) == "Bad"));
            ids = [P.Ids.Good; P.Ids.Bad];
            tc.verifyTrue(all(st.get('LabelSource', ids) == "threshold"));
            tc.verifyTrue(all(st.get('Reviewed', ids)));
            tc.verifyTrue(all(isnan(st.get('ProposalP', ids))));
            tc.verifyEqual(st.get('Label', mine), myLabel, 'a person''s label is never replaced in this mode');
            tc.verifyEqual(st.get('LabelSource', mine), "human");
            others = ~ismember(before.CellID, ids);
            after = st.T;
            tc.verifyEqual(after.Label(others), before.Label(others), 'no other cell changed');
            tc.verifySubstring(app.StatusText, 'Ctrl+Z');
            % the journal says where the labels came from
            j = fileread(st.Paths.journal);
            tc.verifySubstring(j, 'threshold');
            tc.verifySubstring(j, '>= ');
            % the window shows the source as it is now: nothing more to label
            tc.verifyEqual(d.Plan.Counts.Changes, 0);
            % one Ctrl+Z undoes all of it; Ctrl+Y brings it back
            app.undo();
            tCuratorThreshold.idle();
            tc.verifyTrue(all(st.get('Label', ids) == ""));
            tc.verifyFalse(any(st.get('Reviewed', ids)));
            tc.verifyEqual(st.get('Label', mine), myLabel, 'the person''s own earlier label stays');
            app.redo();
            tCuratorThreshold.idle();
            tc.verifyTrue(all(st.get('LabelSource', ids) == "threshold"));
            % the kept cells include threshold Good
            k = st.keptMask();
            tc.verifyTrue(all(k(st.rowsOf(P.Ids.Good)) | st.get('Excluded', P.Ids.Good)));
        end

        function replaceNeverTouchesAuditTilesOrBlindLabels(tc)
            app = tc.openApp();
            st = app.Store;
            ok = st.get('State') == "active" & ~st.get('Excluded') & st.get('Flag') == "" & ...
                isfinite(st.get('rescore'));
            ids = st.get('CellID');
            ids = ids(ok);
            st.setAuditRole(ids(1), "holdout", struct('System', true));
            st.setLabel(ids(2), "Bad", "human");
            st.setLabel(ids(3), "Good", "blind");
            st.setLabel(ids(4), "Good", "human");
            tCuratorThreshold.idle();
            d = tc.openDialog(app);
            d.setScore("rescore");
            lo = min(st.get('rescore')) - 1;           % every cell with a value is above
            d.setThresholds(lo);
            d.setZone("above", "Good");
            d.setMode("replace");
            P = d.Plan;
            tc.verifyEqual(P.Counts.Same, nnz(st.get('Label') == "Good" & st.get('Reviewed') & ...
                st.get('AuditRole') == "" & st.get('LabelSource') ~= "blind" & ok), 'Good stays Good with its source');
            tc.verifyGreaterThanOrEqual(P.Counts.Audit, 2);
            tc.verifyGreaterThanOrEqual(P.Counts.Replaced, 1);
            r = app.applyThreshold(d.Rule);
            tc.verifyTrue(r.Applied, r.Message);
            tc.verifyEqual(st.get('Label', ids(1)), "", 'an audit tile is decided blind, one at a time');
            tc.verifyEqual(st.get('AuditRole', ids(1)), "holdout");
            tc.verifyEqual(st.get('LabelSource', ids(3)), "blind", 'a blind label is evidence');
            tc.verifyEqual([st.get('Label', ids(2)) st.get('LabelSource', ids(2))], ["Good" "threshold"], ...
                'a person''s Bad replaced');
            tc.verifyEqual(st.get('LabelSource', ids(4)), "human", 'a label that agrees keeps its source');
            app.undo();
            tCuratorThreshold.idle();
            tc.verifyEqual([st.get('Label', ids(2)) st.get('LabelSource', ids(2))], ["Bad" "human"], ...
                'the undo brings the person''s label back');
        end

        function aRuleMadeOnAnotherSourceLabelsNothing(tc)
            app = tc.openApp();
            st = app.Store;
            d = tc.openDialog(app);
            n0 = nnz(st.get('Reviewed'));
            r = app.applyThreshold(d.Rule, "some|other|source");
            tc.verifyFalse(r.Applied);
            tc.verifySubstring(r.Message, 'nothing was labeled');
            tc.verifyEqual(nnz(st.get('Reviewed')), n0);
            % a rule that labels nothing
            rule = curation.Threshold.rule('Lo', 0, 'Below', "", 'Above', "");
            r = app.applyThreshold(rule);
            tc.verifyFalse(r.Applied);
            tc.verifyEqual(nnz(st.get('Reviewed')), n0);
            tc.verifyFalse(logical(d.Controls.Apply.Enable) && d.Plan.Counts.Changes == 0, ...
                'Apply is off while the rule changes nothing');
            % the window follows the source on screen
            app.nextSource();
            app.waitForLayout();
            tCuratorThreshold.idle();
            if app.SourceKey ~= "ECM1"
                d.refresh(true);
                tc.verifyEqual(d.Data.Key, app.SourceKey);
            end
        end

        function histogramViewsAndSuggestions(tc)
            app = tc.openApp();
            d = tc.openDialog(app);
            ax = d.Axes;
            for g = curation.Threshold.GROUPINGS
                for s = curation.ThresholdDialog.STYLES
                    d.setGroup(g);
                    d.setStyle(s);
                    tc.verifyNotEmpty(ax.Children, g + "/" + s + " draws something");
                    lo = findobj(ax, 'Tag', 'line:thrLo');
                    tc.verifyNumElements(lo, 1, g + "/" + s + ": the threshold line");
                end
            end
            d.setStyle("stacked");
            d.setLog(true);
            tc.verifyEqual(string(ax.YScale), "log");
            d.setStyle("cumulative");
            tc.verifyEqual(string(ax.YScale), "linear", 'no log scale for the cumulative view');
            d.setBins(25);
            d.setStyle("overlaid");
            d.setLog(false);
            % one threshold: a click moves it there; two thresholds: the nearer line moves
            d.setThresholds(0);
            d.clickAxes(0.4);
            tc.verifyEqual([d.Rule.Lo d.Rule.Hi], [0.4 0.4]);
            d.setSingle(false);
            tc.verifyLessThan(d.Rule.Lo, d.Rule.Hi, 'two thresholds open a band');
            tc.verifyEqual(d.Rule.Middle, "", 'the band is left for a person until it gets a label');
            hi0 = d.Rule.Hi;
            d.clickAxes(hi0 + 0.01);
            tc.verifyEqual(d.Rule.Hi, hi0 + 0.01, 'AbsTol', 1e-12);
            d.dragLine("lo", d.Rule.Hi + 5);
            tc.verifyLessThanOrEqual(d.Rule.Lo, d.Rule.Hi, 'the lower line stops at the upper one');
            tc.verifyNumElements(findobj(ax, 'Tag', 'line:thrHi'), 1);
            % suggestions
            d.setMethod("percentile");
            d.setParam(80);
            v = d.Values(d.Plan.Zone ~= "" | d.Plan.Change);
            tc.verifyEqual(d.Rule.Lo, curation.Threshold.quantile(v, 0.8), 'AbsTol', 1e-9);
            tc.verifyTrue(d.Single);
            for m = ["otsu" "mixture" "valley"]
                d.setMethod(m);
                tc.verifyTrue(isfinite(d.Rule.Lo) && isfinite(d.Rule.Hi), m);
            end
            lo0 = d.Rule.Lo;
            d.setMethod("youden");                     % no labels from a person yet
            tc.verifySubstring(d.StatusText, 'found no threshold');
            tc.verifyEqual(d.Rule.Lo, lo0, 'the thresholds stay');
            d.setMethod("manual");
            d.setScore("score");
            tc.verifyEqual([d.Rule.Lo d.Rule.Hi], [0.5 0.5], 'another score starts at its default');
            tc.verifyEqual(d.Data.Key, "ECM1");
        end
    end
end
