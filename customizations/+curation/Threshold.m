classdef Threshold
%THRESHOLD  Label cells by a score threshold: the rule, which cells it labels and what it would
%   change, how it agrees with the labels a person gave, suggested thresholds, and the histogram
%   data (pure data in, data out). The window is curation.ThresholdDialog; CellCurator.applyThreshold
%   writes a plan through curation.Store with LabelSource "threshold", in one transaction (one undo
%   step). A threshold label is a person's decision about cells that person did not look at one by
%   one: the store keeps it (Kept rule) and records it as such; it never trains a model
%   (curation.Export, curation.TrainingPanel, curation.AssistModel).
%
%   SCORES (curation.Threshold.SCORES)
%     "rescore"   Stage-2 score of the cell's crop (column rescore; the scorer's own scale)
%     "score"     detector confidence (column score, 0-1)
%     "proposal"  the P(Good) the review pages use (curation.Proposals.current: the assist model's
%                 ModelP where there is one, else sigmoid(rescore - cutpoint), else score); NaN
%                 for a row with none of the three (Proposals' own 0.5 for such a row is not a value)
%     "model"     the assist model's P(Good) (column ModelP; NaN before the model's label gate)
%   v = curation.Threshold.values(T, score, key)   one value per row of T (NaN: none)
%   t = curation.Threshold.defaultCut(score, key)  rescore: the cold-start cutpoint of the key's
%                                                  kind (curation.Proposals.cutpoint); else 0.5
%
%   RULE (struct; r = curation.Threshold.rule(Name, Value, ...) fills the defaults,
%   r = curation.Threshold.validate(r) checks one and returns it canonical; a bad field throws
%   curation:Threshold:badRule)
%     Score        "rescore"
%     Lo, Hi       the two thresholds, finite, Lo <= Hi (default: both defaultCut). A value v is in
%                    zone "below"  when v <  Lo,
%                         "middle" when Lo <= v < Hi  (no cell when Lo == Hi: one threshold),
%                         "above"  when v >= Hi.
%     Below, Middle, Above   the label of each zone: "Good" | "Bad" | "Uncertain" | "" (the zone's
%                  cells are left as they are). Defaults: "Bad", "", "Good".
%     Mode         "unlabeled" (default): only cells without a person's label (Reviewed false: no
%                  label, or the experimental auto Bad) | "replace": every cell; a label that
%                  differs from its zone's is replaced, one that agrees is left with its source
%     SkipFlagged  true (default): flagged cells (later, recheck) are left for a person
%
%   WHICH CELLS: P = curation.Threshold.plan(T, v, rule)
%     T: a table with CellID, State, Excluded, Reviewed, Label, LabelSource, Flag, AuditRole
%     (curation.Store column names; a missing column takes the snapshot default). v: one value per
%     row of T. Considered: State "active" and not Excluded (merged, stale and excluded cells are
%     not reviewed either). Of those, never changed, in either mode, first reason that applies:
%       NoScore   no value for the score (NaN)
%       Audit     an audit role (holdout, confirm-audit, ...) or a blind label: that evidence
%                 measures the reviewer and the model, and is decided blind, one cell at a time
%       Flagged   flagged, when SkipFlagged
%       Left      in a zone whose label is ""
%       Labeled   Mode unlabeled: a person's label (Reviewed)
%       Same      already the zone's label from a person (Reviewed): its source stays
%     Every other considered row gets its zone's label.
%     P.Ids        struct Good, Bad, Uncertain: CellIDs (uint32 column) to give that label
%     P.Zone       string per row of T: "below" | "middle" | "above" | "" (not considered, or NaN)
%     P.Target     string per row: the label of its zone ("" when none or not considered)
%     P.Change     logical per row: the row gets P.Target
%     P.Counts     Considered, NoScore, Audit, Flagged, Left, Labeled, Same, Good, Bad,
%                  Uncertain (changes to each label), Changes, Replaced (changes of a row a person
%                  had labeled), ZoneN (struct below, middle, above: considered rows with a value
%                  in each zone)
%     P.ReplacedBy table OldLabel, OldSource, NewLabel, N (the replaced labels; rows sorted by N)
%     P.Rule       the validated rule
%     P.Desc       one line, e.g. "rescore < 0.2 Bad, >= 0.6 Good; cells without a label"
%   s = curation.Threshold.describe(rule)          that line
%
%   AGREEMENT: A = curation.Threshold.agreement(T, v, rule)
%     Over the considered rows with a value, in a zone that has a label, whose label a person gave
%     by looking at the cell (Reviewed, LabelSource human, confirmed, blind or legacy-qc; Good,
%     Bad or Uncertain): N, Agree (the rule gives the same label), Rate, Lo, Hi (95%
%     Clopper-Pearson, curation.Audit.binomialInterval; NaN when N is 0); the same for blind labels
%     only (BlindN, BlindAgree, BlindRate, BlindLo, BlindHi); Zones (table Zone, Label, N, Agree).
%     A label given with a proposal in view leans toward the proposal, and the proposal follows
%     the same scores, so Rate overstates the rule's agreement on cells nobody looked at; the
%     blind labels (shown without a proposal) are free of that lean.
%
%   SUGGESTED THRESHOLDS: [lohi, info] = curation.Threshold.suggest(method, v, opts)
%     lohi = [Lo Hi] (Lo == Hi: one threshold; a NaN side: the method found none, info.Note says
%     why). v: the values (NaN ignored). opts (struct, every field optional): Labels (string per
%     value: a person's label or "", for "youden" and "precision"), Percent (50), Confidence
%     (0.9), Precision (0.95), MinLabels (20). info: Method, Note, and per method its numbers.
%       "otsu"        one threshold maximizing the between-class variance of a 256-bin histogram
%       "valley"      one threshold at the lowest point of the smoothed histogram between its two
%                     highest peaks (a second peak must rise 5% of the highest above the dip
%                     between them; NaN when there is one peak)
%       "mixture"     two Gaussians fitted by EM (started from the Otsu split); Lo and Hi where
%                     the upper component's posterior is 1 - Confidence and Confidence (one
%                     threshold at Confidence 0.5); info Means, Sds, Weights, Iterations
%       "percentile"  one threshold at the Percent-th percentile (curation.Threshold.quantile)
%       "youden"      one threshold from a person's Good and Bad labels: the largest sensitivity +
%                     specificity - 1 (needs MinLabels of each); info J, Sensitivity, Specificity
%       "precision"   a band from a person's labels (Good, Bad, Uncertain): Hi the lowest threshold
%                     at or above which at least Precision of the labeled cells are Good, Lo the
%                     highest below which at least Precision are Bad, each over at least MinLabels
%                     labeled cells (a side not reached is NaN); when Lo would lie above Hi both
%                     are their mean (one threshold)
%
%     t = curation.Threshold.otsu(v), q = curation.Threshold.quantile(v, p)   the helpers alone
%
%   HISTOGRAM
%     e = curation.Threshold.edges(v, nBins)     bin edges over the finite range of v (nBins 0 or
%                                                [] = automatic: Freedman-Diaconis, 10 to 120 bins;
%                                                at least 2 bins, also for a single value)
%     g = curation.Threshold.groupOf(T, by, P)   group name per row of T ("" = not shown): by
%                                                "label" (Good, Bad, Uncertain, Not labeled),
%                                                "source" (One by one, On pages, Threshold, Not
%                                                labeled), "result" (the label after the rule:
%                                                P.Target where P.Change, else the current one),
%                                                "none" (All cells); considered rows only
%     names = curation.Threshold.groupNames(by)  the groups of BY in drawing order
%     N = curation.Threshold.histCounts(v, g, e, names)   bins x groups counts
%
%   See also curation.ThresholdDialog, curation.Store, curation.Proposals, CellCurator.

    properties (Constant)
        SCORES = ["rescore" "score" "proposal" "model"]
        ZONES = ["below" "middle" "above"]
        ZONE_LABELS = ["Good" "Bad" "Uncertain" ""]
        MODES = ["unlabeled" "replace"]
        METHODS = ["otsu" "valley" "mixture" "percentile" "youden" "precision"]
        GROUPINGS = ["label" "source" "result" "none"]
        SEEN_SOURCES = ["human" "confirmed" "blind" "legacy-qc"]   % a person looked at the cell
        ONE_BY_ONE = ["human" "blind" "legacy-qc" "legacy-resolver"]
        SOURCE = "threshold"                                        % the store's LabelSource
    end

    methods (Static)

        %% ------------------------------------------------------------------ scores
        function v = values(T, score, key)
            %VALUES  The value of SCORE for every row of T (NaN: none).
            if nargin < 3, key = ""; end
            score = curation.Threshold.checkScore(score);
            n = height(T);
            switch score
                case "rescore"
                    v = curation.Threshold.numCol(T, 'rescore', n);
                case "score"
                    v = curation.Threshold.numCol(T, 'score', n);
                case "model"
                    v = curation.Threshold.numCol(T, 'ModelP', n);
                case "proposal"
                    if n == 0
                        v = zeros(0, 1);
                        return
                    end
                    v = double(curation.Proposals.current(T, key));
                    v = v(:);
                    none = ~isfinite(curation.Threshold.numCol(T, 'rescore', n)) & ...
                        ~isfinite(curation.Threshold.numCol(T, 'score', n)) & ...
                        ~isfinite(curation.Threshold.numCol(T, 'ModelP', n));
                    v(none) = NaN;
            end
        end

        function t = defaultCut(score, key)
            %DEFAULTCUT  The threshold a score starts at: the cold-start cutpoint for rescore
            %   (where the review's P(Good) is 0.5 before the assist model), else 0.5.
            if nargin < 2, key = ""; end
            score = curation.Threshold.checkScore(score);
            if score == "rescore"
                t = curation.Proposals.cutpoint(curation.Proposals.kindOf(key));
            else
                t = 0.5;
            end
        end

        %% ------------------------------------------------------------------ the rule
        function r = rule(varargin)
            %RULE  A rule with defaults, overridden by Name, Value pairs (or one struct).
            r = struct('Score', "rescore", 'Lo', NaN, 'Hi', NaN, 'Below', "Bad", 'Middle', "", ...
                'Above', "Good", 'Mode', "unlabeled", 'SkipFlagged', true);
            if isscalar(varargin) && isstruct(varargin{1})
                s = varargin{1};
                f = fieldnames(s);
                for k = 1:numel(f), r.(f{k}) = s.(f{k}); end
            else
                if mod(numel(varargin), 2) ~= 0
                    error('curation:Threshold:badRule', 'rule takes Name, Value pairs.');
                end
                for k = 1:2:numel(varargin)
                    r.(char(varargin{k})) = varargin{k + 1};
                end
            end
            fin = @(x) isnumeric(x) && isscalar(x) && isfinite(x);
            if ~fin(r.Lo) && ~fin(r.Hi)
                t = curation.Threshold.defaultCut(r.Score);
                r.Lo = t;
                r.Hi = t;
            elseif ~fin(r.Hi)
                r.Hi = r.Lo;
            elseif ~fin(r.Lo)
                r.Lo = r.Hi;
            end
            r = curation.Threshold.validate(r);
        end

        function r = validate(r)
            %VALIDATE  The rule R checked and canonical (string fields, labels in their case).
            if ~isstruct(r) || ~isscalar(r)
                error('curation:Threshold:badRule', 'A rule is a scalar struct.');
            end
            need = ["Score" "Lo" "Hi" "Below" "Middle" "Above" "Mode" "SkipFlagged"];
            miss = need(~isfield(r, cellstr(need)));
            if ~isempty(miss)
                error('curation:Threshold:badRule', 'The rule lacks %s.', strjoin(miss, ', '));
            end
            out = struct();
            out.Score = curation.Threshold.checkScore(r.Score);
            lo = double(r.Lo);
            hi = double(r.Hi);
            if ~isscalar(lo) || ~isscalar(hi) || ~isfinite(lo) || ~isfinite(hi)
                error('curation:Threshold:badRule', 'Lo and Hi are finite numbers.');
            end
            if lo > hi
                error('curation:Threshold:badRule', 'Lo (%g) is above Hi (%g).', lo, hi);
            end
            out.Lo = lo;
            out.Hi = hi;
            for z = {'Below', 'Middle', 'Above'}
                out.(z{1}) = curation.Threshold.checkLabel(r.(z{1}), z{1});
            end
            m = lower(curation.Threshold.oneText(r.Mode, 'Mode'));
            if ~ismember(m, curation.Threshold.MODES)
                error('curation:Threshold:badRule', 'Mode is "unlabeled" or "replace", not "%s".', m);
            end
            out.Mode = m;
            sf = r.SkipFlagged;
            if ~(islogical(sf) || isnumeric(sf)) || ~isscalar(sf) || isnan(double(sf))
                error('curation:Threshold:badRule', 'SkipFlagged is one logical value.');
            end
            out.SkipFlagged = logical(sf);
            r = out;
        end

        function s = describe(r)
            %DESCRIBE  One line of the rule (journal context, status bar, undo text).
            r = curation.Threshold.validate(r);
            g = @(x) sprintf('%.4g', x);
            name = curation.Threshold.scoreShort(r.Score);
            parts = strings(1, 0);
            if r.Lo == r.Hi
                if r.Below ~= "", parts(end + 1) = "< " + g(r.Lo) + " " + r.Below; end
                if r.Above ~= "", parts(end + 1) = ">= " + g(r.Hi) + " " + r.Above; end
            else
                if r.Below ~= "", parts(end + 1) = "< " + g(r.Lo) + " " + r.Below; end
                if r.Middle ~= "", parts(end + 1) = g(r.Lo) + " to " + g(r.Hi) + " " + r.Middle; end
                if r.Above ~= "", parts(end + 1) = ">= " + g(r.Hi) + " " + r.Above; end
            end
            if isempty(parts), parts = "no zone labels"; end
            if r.Mode == "unlabeled"
                who = "cells without a label";
            else
                who = "all cells, replacing labels";
            end
            if ~r.SkipFlagged, who = who + ", flagged included"; end
            s = char(name + " " + strjoin(parts, ", ") + "; " + who);
        end

        function z = zoneOf(v, r)
            %ZONEOF  "below" | "middle" | "above" per value ("" for NaN).
            v = double(v(:));
            z = strings(numel(v), 1);
            f = isfinite(v);
            z(f & v < r.Lo) = "below";
            z(f & v >= r.Lo & v < r.Hi) = "middle";
            z(f & v >= r.Hi) = "above";
        end

        %% ------------------------------------------------------------------ the plan
        function P = plan(T, v, rule)
            %PLAN  Which rows the rule labels, and what it leaves (see the class help).
            r = curation.Threshold.validate(rule);
            n = height(T);
            v = double(v(:));
            if numel(v) ~= n
                error('curation:Threshold:badArgument', 'v needs one value per row of T (%d, not %d).', ...
                    n, numel(v));
            end
            C = curation.Threshold.cols(T);
            cons = C.State == "active" & ~C.Excluded;
            z = curation.Threshold.zoneOf(v, r);
            z(~cons) = "";
            tgt = curation.Threshold.targetOf(z, r);
            noScore = cons & z == "";
            rest = cons & ~noScore;
            audit = rest & (C.AuditRole ~= "" | C.LabelSource == "blind");
            rest = rest & ~audit;
            flg = rest & C.Flag ~= "" & r.SkipFlagged;
            rest = rest & ~flg;
            left = rest & tgt == "";
            rest = rest & ~left;
            if r.Mode == "unlabeled"
                labeled = rest & C.Reviewed;
            else
                labeled = false(n, 1);
            end
            rest = rest & ~labeled;
            same = rest & C.Reviewed & C.Label == tgt;
            change = rest & ~same;

            P = struct();
            P.Rule = r;
            P.Zone = z;
            P.Target = tgt;
            P.Change = change;
            ids = C.CellID;
            P.Ids = struct('Good', ids(change & tgt == "Good"), 'Bad', ids(change & tgt == "Bad"), ...
                'Uncertain', ids(change & tgt == "Uncertain"));
            c = struct();
            c.Considered = nnz(cons);
            c.NoScore = nnz(noScore);
            c.Audit = nnz(audit);
            c.Flagged = nnz(flg);
            c.Left = nnz(left);
            c.Labeled = nnz(labeled);
            c.Same = nnz(same);
            c.Good = numel(P.Ids.Good);
            c.Bad = numel(P.Ids.Bad);
            c.Uncertain = numel(P.Ids.Uncertain);
            c.Changes = nnz(change);
            rep = change & C.Reviewed;
            c.Replaced = nnz(rep);
            c.ZoneN = struct('below', nnz(z == "below"), 'middle', nnz(z == "middle"), 'above', nnz(z == "above"));
            P.Counts = c;
            P.ReplacedBy = curation.Threshold.replacedTable(C.Label(rep), C.LabelSource(rep), tgt(rep));
            P.Desc = curation.Threshold.describe(r);
        end

        %% ------------------------------------------------------------------ agreement
        function A = agreement(T, v, rule)
            %AGREEMENT  How often the rule gives the label a person gave (see the class help).
            r = curation.Threshold.validate(rule);
            n = height(T);
            v = double(v(:));
            if numel(v) ~= n
                error('curation:Threshold:badArgument', 'v needs one value per row of T.');
            end
            C = curation.Threshold.cols(T);
            cons = C.State == "active" & ~C.Excluded;
            z = curation.Threshold.zoneOf(v, r);
            z(~cons) = "";
            tgt = curation.Threshold.targetOf(z, r);
            seen = cons & C.Reviewed & ismember(C.LabelSource, curation.Threshold.SEEN_SOURCES) ...
                & ismember(C.Label, ["Good" "Bad" "Uncertain"]) & tgt ~= "";
            ag = seen & C.Label == tgt;
            A = struct();
            A.N = nnz(seen);
            A.Agree = nnz(ag);
            [A.Rate, A.Lo, A.Hi] = curation.Threshold.rateCI(A.Agree, A.N);
            bl = seen & C.LabelSource == "blind";
            A.BlindN = nnz(bl);
            A.BlindAgree = nnz(bl & ag);
            [A.BlindRate, A.BlindLo, A.BlindHi] = curation.Threshold.rateCI(A.BlindAgree, A.BlindN);
            Zone = strings(0, 1); Label = strings(0, 1); N = zeros(0, 1); Agree = zeros(0, 1);
            for zz = curation.Threshold.ZONES
                lab = curation.Threshold.targetOf(zz, r);
                if lab == "" || (zz == "middle" && r.Lo == r.Hi), continue; end
                m = seen & z == zz;
                Zone(end + 1, 1) = zz; %#ok<AGROW>
                Label(end + 1, 1) = lab; %#ok<AGROW>
                N(end + 1, 1) = nnz(m); %#ok<AGROW>
                Agree(end + 1, 1) = nnz(m & ag); %#ok<AGROW>
            end
            A.Zones = table(Zone, Label, N, Agree);
        end

        %% ------------------------------------------------------------------ suggestions
        function [lohi, info] = suggest(method, v, opts)
            %SUGGEST  A threshold (or band) from the values (see the class help).
            if nargin < 3 || isempty(opts), opts = struct(); end
            method = lower(curation.Threshold.oneText(method, 'method'));
            if ~ismember(method, curation.Threshold.METHODS)
                error('curation:Threshold:badArgument', 'Unknown method "%s" (%s).', method, ...
                    strjoin(curation.Threshold.METHODS, ', '));
            end
            v = double(v(:));
            labels = strings(numel(v), 1);
            if isfield(opts, 'Labels') && ~isempty(opts.Labels)
                labels = string(opts.Labels(:));
                if numel(labels) ~= numel(v)
                    error('curation:Threshold:badArgument', 'Labels needs one entry per value.');
                end
            end
            ok = isfinite(v);
            labels = labels(ok);
            v = v(ok);
            info = struct('Method', method, 'Note', "");
            lohi = [NaN NaN];
            if numel(v) < 2 || max(v) <= min(v)
                info.Note = "too few distinct values";
                return
            end
            switch method
                case "otsu"
                    t = curation.Threshold.otsu(v);
                    lohi = [t t];
                case "valley"
                    [t, note] = curation.Threshold.valley(v);
                    lohi = [t t];
                    info.Note = note;
                case "mixture"
                    conf = curation.Threshold.optNum(opts, 'Confidence', 0.9);
                    conf = min(max(conf, 1 - conf), 1 - 1e-9);
                    [lohi, M] = curation.Threshold.mixture(v, conf);
                    info.Means = M.Means;
                    info.Sds = M.Sds;
                    info.Weights = M.Weights;
                    info.Iterations = M.Iterations;
                    info.Note = M.Note;
                case "percentile"
                    pc = min(max(curation.Threshold.optNum(opts, 'Percent', 50), 0), 100);
                    t = curation.Threshold.quantile(v, pc / 100);
                    lohi = [t t];
                case "youden"
                    minN = curation.Threshold.optNum(opts, 'MinLabels', 20);
                    [t, J, se, sp, note] = curation.Threshold.youden(v, labels, minN);
                    lohi = [t t];
                    info.J = J;
                    info.Sensitivity = se;
                    info.Specificity = sp;
                    info.Note = note;
                case "precision"
                    prec = min(max(curation.Threshold.optNum(opts, 'Precision', 0.95), 0.5), 1);
                    minN = curation.Threshold.optNum(opts, 'MinLabels', 20);
                    [lohi, note] = curation.Threshold.precisionBand(v, labels, prec, minN);
                    info.Note = note;
            end
        end

        function t = otsu(v)
            %OTSU  The Otsu threshold of the finite values V (NaN without two distinct values).
            v = double(v(isfinite(v)));
            t = NaN;
            if numel(v) < 2 || max(v) <= min(v), return; end
            e = linspace(min(v), max(v), 257);
            h = histcounts(v, e);
            c = (e(1:end - 1) + e(2:end)) / 2;
            p = h / sum(h);
            w = cumsum(p);
            mu = cumsum(p .* c);
            sb = (mu(end) * w - mu) .^ 2 ./ (w .* (1 - w));
            sb(~isfinite(sb)) = 0;
            sb(end) = 0;                                   % every value in one class: no split
            best = find(sb >= max(sb) * (1 - 1e-12));
            k = best(round((1 + numel(best)) / 2));        % the middle of a plateau
            t = e(k + 1);                                  % values >= t are the upper class
        end

        function q = quantile(v, p)
            %QUANTILE  The P-quantile (0-1) of the finite values V: linear interpolation between the
            %   order statistics at position 1 + (n - 1) P (R's type 7, Excel's PERCENTILE.INC;
            %   MATLAB's prctile places the order statistics at (i - 0.5) / n instead, so its values
            %   differ slightly away from the median).
            v = sort(double(v(isfinite(v))));
            n = numel(v);
            if n == 0, q = NaN; return; end
            if n == 1, q = v; return; end
            pos = 1 + (n - 1) * min(max(p, 0), 1);
            k = floor(pos);
            f = pos - k;
            if k >= n
                q = v(n);
            else
                q = v(k) + f * (v(k + 1) - v(k));
            end
        end

        %% ------------------------------------------------------------------ histogram
        function e = edges(v, nBins)
            %EDGES  Bin edges over the finite range of V (see the class help).
            if nargin < 2 || isempty(nBins), nBins = 0; end
            v = double(v(isfinite(v)));
            if isempty(v)
                e = [0 0.5 1];
                return
            end
            lo = min(v);
            hi = max(v);
            if hi <= lo
                d = max(abs(lo) * 0.01, 1e-3);
                e = [lo - d, lo, lo + d];
                return
            end
            nb = round(double(nBins));
            if ~isfinite(nb) || nb <= 0
                iq = curation.Threshold.quantile(v, 0.75) - curation.Threshold.quantile(v, 0.25);
                w = 2 * iq * numel(v) ^ (-1 / 3);
                if w > 0
                    nb = ceil((hi - lo) / w);
                else
                    nb = 30;
                end
                nb = min(max(nb, 10), 120);
            end
            nb = max(nb, 2);
            e = linspace(lo, hi, nb + 1);
        end

        function names = groupNames(by)
            %GROUPNAMES  The groups of grouping BY, in drawing order.
            switch curation.Threshold.checkGrouping(by)
                case {"label", "result"}, names = ["Good" "Bad" "Uncertain" "Not labeled"];
                case "source",            names = ["One by one" "On pages" "Threshold" "Not labeled"];
                case "none",              names = "All cells";
            end
        end

        function g = groupOf(T, by, P)
            %GROUPOF  The group of every row of T for the histogram ("" = not shown).
            by = curation.Threshold.checkGrouping(by);
            C = curation.Threshold.cols(T);
            n = height(T);
            g = strings(n, 1);
            cons = C.State == "active" & ~C.Excluded;
            lab = C.Label;
            lab(~C.Reviewed) = "";
            switch by
                case "label"
                case "result"
                    if nargin < 3 || isempty(P) || ~isfield(P, 'Change') || numel(P.Change) ~= n
                        error('curation:Threshold:badArgument', 'Grouping "result" needs the plan of T.');
                    end
                    lab(P.Change) = P.Target(P.Change);
                case "source"
                    src = C.LabelSource;
                    g(cons & C.Reviewed & ismember(src, curation.Threshold.ONE_BY_ONE)) = "One by one";
                    g(cons & C.Reviewed & src == "confirmed") = "On pages";
                    g(cons & C.Reviewed & src == curation.Threshold.SOURCE) = "Threshold";
                    g(cons & ~C.Reviewed) = "Not labeled";
                    return
                case "none"
                    g(cons) = "All cells";
                    return
            end
            for L = ["Good" "Bad" "Uncertain"]
                g(cons & lab == L) = L;
            end
            g(cons & lab == "") = "Not labeled";
        end

        function N = histCounts(v, g, e, names)
            %HISTCOUNTS  Counts per bin (rows) and group (columns, in NAMES order).
            v = double(v(:));
            g = string(g(:));
            names = string(names);
            N = zeros(numel(e) - 1, numel(names));
            ok = isfinite(v);
            for j = 1:numel(names)
                m = ok & g == names(j);
                if any(m)
                    N(:, j) = histcounts(v(m), e)';
                end
            end
        end

        function s = scoreShort(score)
            %SCORESHORT  The score's short name for one-line texts.
            switch curation.Threshold.checkScore(score)
                case "rescore",  s = "rescore";
                case "score",    s = "detector score";
                case "proposal", s = "P(Good)";
                case "model",    s = "model P(Good)";
            end
        end
    end

    methods (Static, Access = private)
        function s = checkScore(s)
            s = lower(curation.Threshold.oneText(s, 'score'));
            if ~ismember(s, curation.Threshold.SCORES)
                error('curation:Threshold:badRule', 'Unknown score "%s" (%s).', s, ...
                    strjoin(curation.Threshold.SCORES, ', '));
            end
        end

        function by = checkGrouping(by)
            by = lower(curation.Threshold.oneText(by, 'grouping'));
            if ~ismember(by, curation.Threshold.GROUPINGS)
                error('curation:Threshold:badArgument', 'Unknown grouping "%s" (%s).', by, ...
                    strjoin(curation.Threshold.GROUPINGS, ', '));
            end
        end

        function L = checkLabel(x, what)
            s = curation.Threshold.oneText(x, what);
            k = find(strcmpi(curation.Threshold.ZONE_LABELS, s), 1);
            if isempty(k)
                error('curation:Threshold:badRule', '%s is Good, Bad, Uncertain or "" (leave), not "%s".', ...
                    what, s);
            end
            L = curation.Threshold.ZONE_LABELS(k);
        end

        function s = oneText(x, what)
            if isempty(x)
                s = "";
                return
            end
            if ~(ischar(x) || (isstring(x) && isscalar(x)))
                error('curation:Threshold:badRule', '%s takes one text value.', what);
            end
            s = strip(string(x));
        end

        function x = optNum(opts, name, def)
            x = def;
            if isfield(opts, name) && ~isempty(opts.(name))
                y = double(opts.(name));
                if isscalar(y) && isfinite(y), x = y; end
            end
        end

        function tgt = targetOf(z, r)
            tgt = strings(numel(z), 1);
            tgt(z == "below") = r.Below;
            tgt(z == "middle") = r.Middle;
            tgt(z == "above") = r.Above;
        end

        function C = cols(T)
            % the columns plan, agreement and groupOf read, with the snapshot defaults
            n = height(T);
            names = T.Properties.VariableNames;
            C = struct();
            if ismember('CellID', names)
                C.CellID = uint32(T.CellID(:));
            else
                C.CellID = uint32((1:n)');
            end
            C.State = curation.Threshold.textCol(T, 'State', "active", n);
            C.Excluded = curation.Threshold.logicalCol(T, 'Excluded', n);
            C.Reviewed = curation.Threshold.logicalCol(T, 'Reviewed', n);
            C.Label = curation.Threshold.textCol(T, 'Label', "", n);
            C.LabelSource = curation.Threshold.textCol(T, 'LabelSource', "", n);
            C.Flag = curation.Threshold.textCol(T, 'Flag', "", n);
            C.AuditRole = curation.Threshold.textCol(T, 'AuditRole', "", n);
        end

        function c = textCol(T, name, def, n)
            if ismember(name, T.Properties.VariableNames)
                c = string(T.(name)(:));
                c(ismissing(c)) = "";
            else
                c = repmat(string(def), n, 1);
            end
        end

        function c = logicalCol(T, name, n)
            if ismember(name, T.Properties.VariableNames)
                x = T.(name)(:);
                if islogical(x)
                    c = x;
                else
                    x = double(x);
                    c = isfinite(x) & x ~= 0;
                end
            else
                c = false(n, 1);
            end
        end

        function c = numCol(T, name, n)
            if ismember(name, T.Properties.VariableNames)
                c = double(T.(name)(:));
            else
                c = nan(n, 1);
            end
        end

        function [rate, lo, hi] = rateCI(k, n)
            if n == 0
                rate = NaN; lo = NaN; hi = NaN;
                return
            end
            rate = k / n;
            ci = curation.Audit.binomialInterval(k, n, 0.95);
            lo = ci(1);
            hi = ci(2);
        end

        function R = replacedTable(old, src, nw)
            OldLabel = strings(0, 1); OldSource = strings(0, 1); NewLabel = strings(0, 1); N = zeros(0, 1);
            if ~isempty(old)
                key = old + "|" + src + "|" + nw;
                [u, ia, j] = unique(key);
                N = accumarray(j(:), 1, [numel(u) 1]);
                OldLabel = old(ia);
                OldSource = src(ia);
                NewLabel = nw(ia);
            end
            R = table(OldLabel, OldSource, NewLabel, N);
            if height(R) > 1
                R = sortrows(R, 'N', 'descend');
            end
        end

        function [t, note] = valley(v)
            note = "";
            t = NaN;
            e = curation.Threshold.edges(v, 0);
            if numel(e) - 1 < 20
                e = linspace(min(v), max(v), 21);
            end
            h = histcounts(v, e);
            c = (e(1:end - 1) + e(2:end)) / 2;
            sig = 1.5;
            x = -ceil(3 * sig):ceil(3 * sig);
            k = exp(-x .^ 2 / (2 * sig ^ 2));
            k = k / sum(k);
            hs = conv(h, k, 'same');
            left = [-Inf hs(1:end - 1)];
            right = [hs(2:end) -Inf];
            pk = find(hs > left & hs >= right);
            if numel(pk) < 2
                note = "the histogram has one peak: no valley";
                return
            end
            [~, o] = sort(hs(pk), 'descend');
            pk = pk(o);
            k1 = pk(1);
            for i = 2:numel(pk)
                k2 = pk(i);
                a = min(k1, k2);
                b = max(k1, k2);
                [dip, j] = min(hs(a:b));
                if hs(k2) - dip >= 0.05 * hs(k1) && j > 1 && j < b - a + 1
                    t = c(a + j - 1);
                    return
                end
            end
            note = "no second peak rises clearly above the dip between them: no valley";
        end

        function [lohi, M] = mixture(v, conf)
            M = struct('Means', [NaN NaN], 'Sds', [NaN NaN], 'Weights', [NaN NaN], 'Iterations', 0, 'Note', "");
            lohi = [NaN NaN];
            t0 = curation.Threshold.otsu(v);
            if ~isfinite(t0)
                M.Note = "too few distinct values";
                return
            end
            rng0 = max(v) - min(v);
            floorSd = max(rng0 * 1e-3, eps);
            up = v >= t0;
            if nnz(up) < 2 || nnz(~up) < 2
                M.Note = "the values do not split in two";
                return
            end
            m = [mean(v(~up)) mean(v(up))];
            s = max([std(v(~up)) std(v(up))], floorSd);
            w = [nnz(~up) nnz(up)] / numel(v);
            llOld = -Inf;
            it = 0;
            for it = 1:500
                lp1 = log(w(1)) - log(s(1)) - 0.5 * ((v - m(1)) / s(1)) .^ 2;
                lp2 = log(w(2)) - log(s(2)) - 0.5 * ((v - m(2)) / s(2)) .^ 2;
                mx = max(lp1, lp2);
                ll = sum(mx + log(exp(lp1 - mx) + exp(lp2 - mx)));
                r2 = 1 ./ (1 + exp(lp1 - lp2));
                r1 = 1 - r2;
                n1 = sum(r1);
                n2 = sum(r2);
                if n1 < 1e-9 || n2 < 1e-9
                    M.Note = "one component took every value";
                    break
                end
                w = [n1 n2] / numel(v);
                m = [sum(r1 .* v) / n1, sum(r2 .* v) / n2];
                s = max([sqrt(sum(r1 .* (v - m(1)) .^ 2) / n1), sqrt(sum(r2 .* (v - m(2)) .^ 2) / n2)], floorSd);
                if abs(ll - llOld) <= 1e-9 * max(1, abs(ll)), break; end
                llOld = ll;
            end
            if m(1) > m(2)
                m = fliplr(m); s = fliplr(s); w = fliplr(w);
            end
            M.Means = m; M.Sds = s; M.Weights = w; M.Iterations = it;
            if M.Note ~= "", return; end
            % the posterior of the upper component over the values' range; the band runs outward
            % from where it is nearest 0.5 between the two means (with unequal widths the wider
            % component wins both tails again, so only the crossing between the means counts)
            x = linspace(min(v), max(v), 4001)';
            lq1 = log(w(1)) - log(s(1)) - 0.5 * ((x - m(1)) / s(1)) .^ 2;
            lq2 = log(w(2)) - log(s(2)) - 0.5 * ((x - m(2)) / s(2)) .^ 2;
            q = 1 ./ (1 + exp(lq1 - lq2));
            between = find(x >= m(1) & x <= m(2));
            if isempty(between), between = (1:numel(x))'; end
            [~, j] = min(abs(q(between) - 0.5));
            ic = between(j);
            iHi = find(q(ic:end) >= conf, 1) + ic - 1;
            iLo = find(q(1:ic) <= 1 - conf, 1, 'last');
            if conf <= 0.5 + 1e-9 && ~isempty(iHi)
                lohi = [x(iHi) x(iHi)];
                return
            end
            notes = strings(1, 0);
            if isempty(iLo)
                notes(end + 1) = "the lower Gaussian never reaches that confidence";
            else
                lohi(1) = x(iLo);
            end
            if isempty(iHi)
                notes(end + 1) = "the upper Gaussian never reaches that confidence";
            else
                lohi(2) = x(iHi);
            end
            M.Note = strjoin(notes, "; ");
        end

        function [t, J, se, sp, note] = youden(v, labels, minN)
            t = NaN; J = NaN; se = NaN; sp = NaN; note = "";
            g = labels == "Good";
            b = labels == "Bad";
            if nnz(g) < minN || nnz(b) < minN
                note = sprintf("needs %d Good and %d Bad labels from a person (has %d and %d)", ...
                    minN, minN, nnz(g), nnz(b));
                return
            end
            m = g | b;
            x = v(m);
            gl = g(m);
            [u, ~, j] = unique(x);
            cg = accumarray(j, double(gl), [numel(u) 1]);
            cb = accumarray(j, double(~gl), [numel(u) 1]);
            nG = sum(cg);
            nB = sum(cb);
            aboveG = flipud(cumsum(flipud(cg)));          % Good with value >= u(k)
            belowB = [0; cumsum(cb(1:end - 1))];          % Bad with value <  u(k)
            Jk = aboveG / nG + belowB / nB - 1;
            [J, k] = max(Jk);
            se = aboveG(k) / nG;
            sp = belowB(k) / nB;
            if k == 1
                t = u(1);
            else
                t = (u(k - 1) + u(k)) / 2;
            end
        end

        function [lohi, note] = precisionBand(v, labels, prec, minN)
            lohi = [NaN NaN];
            note = "";
            m = ismember(labels, ["Good" "Bad" "Uncertain"]);
            if nnz(m) < minN
                note = sprintf("needs %d labels from a person (has %d)", minN, nnz(m));
                return
            end
            x = v(m);
            L = labels(m);
            [u, ~, j] = unique(x);
            k = numel(u);
            nAll = accumarray(j, 1, [k 1]);
            nGood = accumarray(j, double(L == "Good"), [k 1]);
            nBad = accumarray(j, double(L == "Bad"), [k 1]);
            mid = [u(1); (u(1:end - 1) + u(2:end)) / 2];   % boundary below u(i)
            % above: values >= u(i)
            aAll = flipud(cumsum(flipud(nAll)));
            aGood = flipud(cumsum(flipud(nGood)));
            okHi = find(aAll >= minN & aGood ./ aAll >= prec, 1, 'first');
            % below: values < u(i), i = 2..k
            bAll = [0; cumsum(nAll(1:end - 1))];
            bBad = [0; cumsum(nBad(1:end - 1))];
            okLo = find(bAll >= minN & bBad ./ max(bAll, 1) >= prec, 1, 'last');
            notes = strings(1, 0);
            if ~isempty(okHi)
                lohi(2) = mid(okHi);
            else
                notes(end + 1) = sprintf("no range above a threshold holds %.0f%% Good", 100 * prec);
            end
            if ~isempty(okLo)
                lohi(1) = mid(okLo);
            else
                notes(end + 1) = sprintf("no range below a threshold holds %.0f%% Bad", 100 * prec);
            end
            if all(isfinite(lohi)) && lohi(1) > lohi(2)
                t = mean(lohi);
                lohi = [t t];
                notes(end + 1) = "the Good and Bad ranges overlap: one threshold between them";
            end
            note = strjoin(notes, "; ");
        end
    end
end
