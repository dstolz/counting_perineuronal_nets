classdef tThreshold < matlab.unittest.TestCase
%tThreshold  curation.Threshold (pure: the rule, its zones, the plan of what it labels and leaves,
%   the agreement with a person's labels, the suggested thresholds, the histogram data) and the
%   store's "threshold" label source (a person's decision: reviewed and kept, never overwritten by
%   auto, never a training label; one undo step per call).
%
%   Run: pwsh -File tools\Run-Tests.ps1 tThreshold

    methods (TestClassSetup)
        function addPaths(tc)
            here = fileparts(mfilename('fullpath'));
            tc.applyFixture(matlab.unittest.fixtures.PathFixture(fullfile(fileparts(here), 'customizations')));
        end
    end

    %% ---- the rule --------------------------------------------------------------------------------
    methods (Test)
        function ruleDefaultsAndValidation(tc)
            r = curation.Threshold.rule();
            tc.verifyEqual(r.Score, "rescore");
            tc.verifyEqual([r.Lo r.Hi], [0 0], 'no key: the cutpoint of an unknown kind (0)');
            tc.verifyEqual([r.Below r.Middle r.Above], ["Bad" "" "Good"]);
            tc.verifyEqual(r.Mode, "unlabeled");
            tc.verifyTrue(r.SkipFlagged);
            r = curation.Threshold.rule('Score', "PROPOSAL", 'Lo', 0.2, 'Hi', 0.8, 'Middle', "uncertain", ...
                'Mode', "Replace");
            tc.verifyEqual(r.Score, "proposal");
            tc.verifyEqual(r.Middle, "Uncertain", 'labels in their canonical case');
            tc.verifyEqual(r.Mode, "replace");
            r = curation.Threshold.rule('Lo', 0.3);
            tc.verifyEqual([r.Lo r.Hi], [0.3 0.3], 'one threshold given: both');
            tc.verifyError(@() curation.Threshold.rule('Lo', 1, 'Hi', 0), 'curation:Threshold:badRule');
            tc.verifyError(@() curation.Threshold.rule('Above', "Maybe"), 'curation:Threshold:badRule');
            tc.verifyError(@() curation.Threshold.rule('Mode', "all"), 'curation:Threshold:badRule');
            tc.verifyError(@() curation.Threshold.rule('Score', "area"), 'curation:Threshold:badRule');
            tc.verifyError(@() curation.Threshold.validate(struct('Score', "score")), 'curation:Threshold:badRule');
            tc.verifyEqual(curation.Threshold.defaultCut("rescore", "ECM1"), curation.Proposals.cutpoint("pnn"));
            tc.verifyEqual(curation.Threshold.defaultCut("rescore", "PV2"), curation.Proposals.cutpoint("pv"));
            tc.verifyEqual(curation.Threshold.defaultCut("model", "PV2"), 0.5);
        end

        function zonesAreHalfOpen(tc)
            r = curation.Threshold.rule('Lo', 0, 'Hi', 1);
            tc.verifyEqual(curation.Threshold.zoneOf([-1 0 0.5 1 NaN], r), ["below"; "middle"; "middle"; "above"; ""]);
            r = curation.Threshold.rule('Lo', 0.5);
            tc.verifyEqual(curation.Threshold.zoneOf([0.49 0.5 2], r), ["below"; "above"; "above"], ...
                'one threshold: no middle, and the threshold itself is above');
        end

        function describeNamesTheRule(tc)
            s = curation.Threshold.describe(curation.Threshold.rule('Lo', -0.5, 'Hi', 0.25, 'Middle', "Uncertain"));
            tc.verifySubstring(s, 'rescore');
            tc.verifySubstring(s, '< -0.5 Bad');
            tc.verifySubstring(s, '-0.5 to 0.25 Uncertain');
            tc.verifySubstring(s, '>= 0.25 Good');
            tc.verifySubstring(s, 'cells without a label');
            s = curation.Threshold.describe(curation.Threshold.rule('Score', "model", 'Lo', 0.9, 'Below', "", ...
                'Mode', "replace", 'SkipFlagged', false));
            tc.verifySubstring(s, 'model P(Good) >= 0.9 Good');
            tc.verifyFalse(contains(s, 'Bad'), 'a zone left as it is is not named');
            tc.verifySubstring(s, 'replacing labels');
            tc.verifySubstring(s, 'flagged included');
        end

        function valuesOfEachScore(tc)
            c = curation.Proposals.cutpoint("pv");
            T = table(uint32((1:4)'), [0.3; NaN; NaN; NaN], [NaN; 0.8; NaN; NaN], [NaN; NaN; 0.7; NaN], ...
                'VariableNames', {'CellID', 'rescore', 'score', 'ModelP'});
            v = curation.Threshold.values(T, "proposal", "PV2");
            tc.verifyEqual(v(1), 1 / (1 + exp(-(0.3 - c))), 'AbsTol', 1e-12, 'cold start from rescore');
            tc.verifyEqual(v(2), 0.8, 'the detector score where there is no rescore');
            tc.verifyEqual(v(3), 0.7, 'the model where it has a value');
            tc.verifyTrue(isnan(v(4)), 'no score at all: no value (not the 0.5 of the proposals)');
            tc.verifyEqual(curation.Threshold.values(T, "model"), T.ModelP);
            tc.verifyEqual(curation.Threshold.values(T, "score"), T.score);
            tc.verifyEqual(curation.Threshold.values(T, "rescore"), T.rescore);
            tc.verifyEqual(curation.Threshold.values(T(:, 1), "rescore"), nan(4, 1), 'a missing column: NaN');
        end
    end

    %% ---- the plan --------------------------------------------------------------------------------
    methods (Test)
        function unlabeledModeKeepsEveryPersonsLabel(tc)
            T = tThreshold.caseTable();
            P = curation.Threshold.plan(T, T.rescore, curation.Threshold.rule('Lo', 0));
            c = P.Counts;
            tc.verifyEqual(c.Considered, 11, 'active and not excluded');
            tc.verifyEqual([c.NoScore c.Audit c.Flagged c.Left c.Labeled c.Same], [1 2 1 0 4 0]);
            tc.verifyEqual([c.Good c.Bad c.Uncertain c.Changes c.Replaced], [2 1 0 3 0]);
            tc.verifyEqual(P.Ids.Good, uint32([2; 6]), 'an unlabeled cell and an auto Bad (no person decided it)');
            tc.verifyEqual(P.Ids.Bad, uint32(1));
            tc.verifyEmpty(P.Ids.Uncertain);
            tc.verifyEqual(c.ZoneN, struct('below', 4, 'middle', 0, 'above', 6));
            tc.verifyEqual(height(P.ReplacedBy), 0);
            tc.verifyEqual(P.Zone([10 11 13]), strings(3, 1), 'merged, excluded and stale rows are not considered');
            tc.verifySubstring(P.Desc, 'cells without a label');
        end

        function replaceModeReplacesOnlyLabelsThatDiffer(tc)
            T = tThreshold.caseTable();
            P = curation.Threshold.plan(T, T.rescore, curation.Threshold.rule('Lo', 0, 'Mode', "replace"));
            c = P.Counts;
            tc.verifyEqual([c.NoScore c.Audit c.Flagged c.Labeled c.Same], [1 2 1 0 1]);
            tc.verifyEqual(P.Ids.Good, uint32([2; 4; 6; 14]));
            tc.verifyEqual(P.Ids.Bad, uint32([1; 3]));
            tc.verifyEqual([c.Changes c.Replaced], [6 3]);
            tc.verifyFalse(P.Change(5), 'a label that agrees keeps its source');
            tc.verifyFalse(any(P.Change([8 9])), 'audit tiles and blind labels are never changed');
            R = P.ReplacedBy;
            tc.verifyEqual(sum(R.N), 3);
            key = R.OldLabel + "|" + R.OldSource + "|" + R.NewLabel;
            tc.verifyEqual(sort(key), sort(["Good|human|Bad"; "Bad|confirmed|Good"; "Bad|threshold|Good"]));
            % flagged cells only when asked
            P = curation.Threshold.plan(T, T.rescore, curation.Threshold.rule('Lo', 0, 'Mode', "replace", ...
                'SkipFlagged', false));
            tc.verifyTrue(P.Change(7));
            tc.verifyEqual(P.Counts.Flagged, 0);
        end

        function middleZoneLabeledOrLeft(tc)
            v = [-2; -1; 0; 1; 2];
            T = table(uint32((1:5)'), v, 'VariableNames', {'CellID', 'rescore'});   % defaults: active, unlabeled
            P = curation.Threshold.plan(T, v, curation.Threshold.rule('Lo', -1, 'Hi', 1));
            tc.verifyEqual(P.Zone, ["below"; "middle"; "middle"; "above"; "above"]);
            tc.verifyEqual(P.Counts.Left, 2, 'the middle is left for a person');
            tc.verifyEqual(P.Ids.Bad, uint32(1));
            tc.verifyEqual(P.Ids.Good, uint32([4; 5]));
            P = curation.Threshold.plan(T, v, curation.Threshold.rule('Lo', -1, 'Hi', 1, 'Middle', "Uncertain"));
            tc.verifyEqual(P.Ids.Uncertain, uint32([2; 3]));
            tc.verifyEqual(P.Counts.Left, 0);
            tc.verifyError(@() curation.Threshold.plan(T, v(1:4), curation.Threshold.rule()), ...
                'curation:Threshold:badArgument');
        end

        function agreementCountsOnlyLabelsAPersonLookedAt(tc)
            src = ["human"; "human"; "confirmed"; "blind"; "blind"; "legacy-qc"; "threshold"; "legacy-resolver"; ""; "human"; "human"];
            lab = ["Good"; "Bad"; "Bad"; "Good"; "Good"; "Uncertain"; "Good"; "Bad"; ""; "Good"; "Good"];
            v = [2; 2; -2; -2; 2; 2; 2; -2; 2; 2; NaN];
            n = numel(v);
            T = table(uint32((1:n)'), repmat("active", n, 1), [false(9, 1); true; false], src ~= "", lab, src, v, ...
                'VariableNames', {'CellID', 'State', 'Excluded', 'Reviewed', 'Label', 'LabelSource', 'rescore'});
            A = curation.Threshold.agreement(T, v, curation.Threshold.rule('Lo', 0));
            tc.verifyEqual([A.N A.Agree], [6 3], 'threshold, legacy-resolver, unlabeled, excluded and NaN rows left out');
            tc.verifyEqual(A.Rate, 0.5);
            tc.verifyLessThan(A.Lo, 0.5);
            tc.verifyGreaterThan(A.Hi, 0.5);
            tc.verifyEqual([A.BlindN A.BlindAgree], [2 1]);
            Z = A.Zones;
            tc.verifyEqual(Z.Zone, ["below"; "above"]);
            tc.verifyEqual([Z.N Z.Agree], [2 1; 4 2]);
            A = curation.Threshold.agreement(T, v, curation.Threshold.rule('Lo', 0, 'Above', ""));
            tc.verifyEqual([A.N A.Agree], [2 1], 'a zone left as it is says nothing');
            T.Reviewed(:) = false;
            A = curation.Threshold.agreement(T, v, curation.Threshold.rule('Lo', 0));
            tc.verifyEqual(A.N, 0);
            tc.verifyTrue(isnan(A.Rate));
        end
    end

    %% ---- suggested thresholds --------------------------------------------------------------------
    methods (Test)
        function suggestionsFindTheGapBetweenTwoGroups(tc)
            rs = RandStream('mt19937ar', 'Seed', 7);
            v = [-2 + 0.4 * randn(rs, 600, 1); 2 + 0.4 * randn(rs, 400, 1)];
            for m = ["otsu" "valley" "mixture"]
                [t, info] = curation.Threshold.suggest(m, v);
                tc.verifyTrue(all(isfinite(t)), m + ": " + string(info.Note));
                tc.verifyGreaterThan(min(t), -1, m);
                tc.verifyLessThan(max(t), 1, m);
                tc.verifyLessThanOrEqual(t(1), t(2), m);
            end
            [t, info] = curation.Threshold.suggest("mixture", v, struct('Confidence', 0.9));
            tc.verifyEqual(info.Means, [-2 2], 'AbsTol', 0.15);
            tc.verifyEqual(info.Sds, [0.4 0.4], 'AbsTol', 0.1);
            tc.verifyEqual(info.Weights, [0.6 0.4], 'AbsTol', 0.05);
            tc.verifyLessThan(t(1), t(2), 'the 10%-90% posterior band');
            t5 = curation.Threshold.suggest("mixture", v, struct('Confidence', 0.5));
            tc.verifyEqual(t5(1), t5(2), 'confidence 0.5: one threshold');
            tc.verifyGreaterThanOrEqual(t5(1), t(1));
            tc.verifyLessThanOrEqual(t5(1), t(2));
            tc.verifyError(@() curation.Threshold.suggest("kmeans", v), 'curation:Threshold:badArgument');
            [t, info] = curation.Threshold.suggest("otsu", [1; 1; 1]);
            tc.verifyTrue(all(isnan(t)));
            tc.verifySubstring(char(info.Note), 'distinct');
        end

        function valleyNeedsTwoPeaks(tc)
            u = sqrt(2) * erfinv(2 * ((1:2000)' - 0.5) / 2000 - 1);     % normal quantiles: one smooth peak
            [t, info] = curation.Threshold.suggest("valley", u);
            tc.verifyTrue(all(isnan(t)));
            tc.verifyNotEmpty(char(info.Note));
        end

        function percentileInterpolates(tc)
            v = (1:11)';
            tc.verifyEqual(curation.Threshold.suggest("percentile", v, struct('Percent', 50)), [6 6]);
            tc.verifyEqual(curation.Threshold.suggest("percentile", v, struct('Percent', 0)), [1 1]);
            tc.verifyEqual(curation.Threshold.suggest("percentile", v, struct('Percent', 100)), [11 11]);
            tc.verifyEqual(curation.Threshold.suggest("percentile", v, struct('Percent', 25)), [3.5 3.5]);
            tc.verifyEqual(curation.Threshold.suggest("percentile", [v; NaN], struct('Percent', 50)), [6 6], 'NaN ignored');
        end

        function labelMethodsUseTheLabels(tc)
            v = [(1:30)'; (41:70)'; 100];
            lab = [repmat("Bad", 30, 1); repmat("Good", 30, 1); ""];       % the last: no label
            [t, info] = curation.Threshold.suggest("youden", v, struct('Labels', lab));
            tc.verifyEqual(t, [35.5 35.5], 'halfway between the classes');
            tc.verifyEqual(info.J, 1);
            tc.verifyEqual([info.Sensitivity info.Specificity], [1 1]);
            [t, info] = curation.Threshold.suggest("youden", v, struct('Labels', lab, 'MinLabels', 31));
            tc.verifyTrue(all(isnan(t)));
            tc.verifySubstring(char(info.Note), 'needs 31');
            tc.verifyError(@() curation.Threshold.suggest("youden", v, struct('Labels', lab(1:10))), ...
                'curation:Threshold:badArgument');
            % precision: Bad 1-40, Good 61-100, alternating in between
            v = (1:100)';
            lab = strings(100, 1);
            lab(1:40) = "Bad";
            lab(61:100) = "Good";
            lab(41:2:59) = "Good";
            lab(42:2:60) = "Bad";
            t = curation.Threshold.suggest("precision", v, struct('Labels', lab, 'Precision', 0.95, 'MinLabels', 10));
            tc.verifyEqual(t, [44.5 56.5]);
            tc.verifyGreaterThanOrEqual(mean(lab(v >= t(2)) == "Good"), 0.95);
            tc.verifyGreaterThanOrEqual(mean(lab(v < t(1)) == "Bad"), 0.95);
            % separable: the two ranges overlap, one threshold between them
            v = [(1:30)'; (41:70)'];
            lab = [repmat("Bad", 30, 1); repmat("Good", 30, 1)];
            [t, info] = curation.Threshold.suggest("precision", v, struct('Labels', lab, 'Precision', 0.95, 'MinLabels', 10));
            tc.verifyEqual(t(1), t(2));
            tc.verifySubstring(char(info.Note), 'overlap');
            tc.verifyGreaterThanOrEqual(mean(lab(v >= t(2)) == "Good"), 0.95);
            tc.verifyGreaterThanOrEqual(mean(lab(v < t(1)) == "Bad"), 0.95);
        end
    end

    %% ---- histogram data --------------------------------------------------------------------------
    methods (Test)
        function edgesAndGroups(tc)
            e = curation.Threshold.edges([5 5 5], 0);
            tc.verifyNumElements(e, 3, 'a single value still has two bins');
            tc.verifyLessThan(e(1), 5);
            tc.verifyGreaterThan(e(end), 5);
            tc.verifyEqual(curation.Threshold.edges([0 1], 4), linspace(0, 1, 5));
            e = curation.Threshold.edges((1:1000)', 0);
            tc.verifyGreaterThanOrEqual(numel(e) - 1, 10);
            tc.verifyLessThanOrEqual(numel(e) - 1, 120);
            tc.verifyNumElements(curation.Threshold.edges(NaN(3, 1), 0), 3);

            T = tThreshold.caseTable();
            v = T.rescore;
            P = curation.Threshold.plan(T, v, curation.Threshold.rule('Lo', 0));
            g = curation.Threshold.groupOf(T, "label");
            tc.verifyEqual(g([1 3 4 6 9 14]), ["Not labeled"; "Good"; "Bad"; "Not labeled"; "Good"; "Bad"]);
            tc.verifyEqual(g([10 11 13]), strings(3, 1), 'merged, excluded, stale: not drawn');
            g = curation.Threshold.groupOf(T, "source");
            tc.verifyEqual(g([1 3 4 9 14]), ["Not labeled"; "One by one"; "On pages"; "One by one"; "Threshold"]);
            g = curation.Threshold.groupOf(T, "result", P);
            tc.verifyEqual(g([1 2 3 6]), ["Bad"; "Good"; "Good"; "Good"], 'after the rule (unlabeled mode)');
            tc.verifyError(@() curation.Threshold.groupOf(T, "result"), 'curation:Threshold:badArgument');
            tc.verifyEqual(curation.Threshold.groupOf(T, "none") == "All cells", g ~= "");
            names = curation.Threshold.groupNames("label");
            g = curation.Threshold.groupOf(T, "label");
            m = g ~= "" & isfinite(v);
            N = curation.Threshold.histCounts(v, g, curation.Threshold.edges(v(m), 4), names);
            tc.verifySize(N, [4 numel(names)]);
            for k = 1:numel(names)
                tc.verifyEqual(sum(N(:, k)), nnz(m & g == names(k)), names(k));
            end
        end
    end

    %% ---- the store's "threshold" source ----------------------------------------------------------
    methods (Test)
        function storeKeepsThresholdLabelsAsAPersonsDecision(tc)
            s = curation.Store.fromTable(tThreshold.mkLocs(6), struct('Key', 'PV2', 'UmPerPixel', 0.645, ...
                'Reviewer', 'tester'));
            tc.addTeardown(@() delete(s));
            s.beginBatch('Label by threshold');
            s.setLabel([1 2], "Good", "threshold", struct('ProposalP', NaN, 'Queue', "threshold", 'PageId', "rule"));
            s.setLabel(3, "Bad", "threshold", struct('ProposalP', NaN));
            s.endBatch();
            tc.verifyEqual(s.get('LabelSource', [1 2 3]), ["threshold"; "threshold"; "threshold"]);
            tc.verifyTrue(all(s.get('Reviewed', [1 2 3])));
            tc.verifyEqual(s.get('Reviewer', 1), "tester");
            tc.verifyTrue(all(isnan(s.get('ProposalP', [1 2 3]))), 'no proposal was shown');
            m = s.keptMask();
            tc.verifyEqual(m(s.rowsOf([1 2 3]))', [true true false], 'threshold Good is kept');
            c = s.counts();
            tc.verifyEqual([c.reviewed c.kept c.toReview], [3 2 3]);
            s.setLabel([1 4], "Bad", "auto");               % auto never overwrites a person's decision
            tc.verifyEqual(s.get('Label', [1 4]), ["Good"; "Bad"]);
            tc.verifyEqual(s.get('LabelSource', [1 4]), ["threshold"; "auto"]);
            % never a training label: the assist model and the scorer export leave them out
            T = s.T;
            tc.verifyFalse(any(curation.AssistModel.trainingMask(T) & T.LabelSource == "threshold"));
            tc.verifyFalse(any(curation.TrainingPanel.trainMask(T) & T.LabelSource == "threshold"));
            % the batch is one undo step
            tc.verifyTrue(s.undo());                        % the auto label
            tc.verifyTrue(s.undo());                        % the whole threshold batch
            tc.verifyTrue(all(s.get('Label') == ""));
            tc.verifyTrue(all(~s.get('Reviewed')));
            tc.verifyFalse(s.CanUndo);
        end
    end

    %% ---- fixtures --------------------------------------------------------------------------------
    methods (Static)
        function T = caseTable()
            %CASETABLE  One row per case of the plan (rescore -2 below, 2 above a threshold at 0).
            %   id state    excl   reviewed label        source       flag     role       rescore
            C = {
                1  "active" false false ""          ""           ""       ""         -2
                2  "active" false false ""          ""           ""       ""          2
                3  "active" false true  "Good"      "human"      ""       ""         -2
                4  "active" false true  "Bad"       "confirmed"  ""       ""          2
                5  "active" false true  "Good"      "human"      ""       ""          2
                6  "active" false false "Bad"       "auto"       ""       ""          2
                7  "active" false false ""          ""           "later"  ""          2
                8  "active" false false ""          ""           ""       "holdout"  -2
                9  "active" false true  "Good"      "blind"      ""       ""         -2
                10 "merged" false false ""          ""           ""       ""          2
                11 "active" true  false ""          ""           ""       ""          2
                12 "active" false false ""          ""           ""       ""        NaN
                13 "stale"  false false ""          ""           ""       ""          2
                14 "active" false true  "Bad"       "threshold"  ""       ""          2
                };
            T = table(uint32([C{:, 1}]'), string(C(:, 2)), logical([C{:, 3}]'), logical([C{:, 4}]'), ...
                string(C(:, 5)), string(C(:, 6)), string(C(:, 7)), string(C(:, 8)), [C{:, 9}]', ...
                'VariableNames', {'CellID', 'State', 'Excluded', 'Reviewed', 'Label', 'LabelSource', 'Flag', ...
                'AuditRole', 'rescore'});
        end

        function L = mkLocs(n)
            x = 100 * (1:n)';
            L = table(x, 100 + 0 * x, zeros(n, 1), linspace(0.5, 0.9, n)', repmat("img.tif", n, 1), zeros(n, 1), ...
                (1:n)' + 0.5, 'VariableNames', {'X', 'Y', 'class', 'score', 'imgName', 'thr', 'rescore'});
        end
    end
end
