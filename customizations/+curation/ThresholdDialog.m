classdef ThresholdDialog < handle
    %THRESHOLDDIALOG  CellCurator's Label by threshold window: histograms of a score over the cells of
    %   the source on screen, a rule (one or two thresholds, a label per zone, which cells), a preview
    %   of what the rule would change and of how it agrees with the labels a person gave, and Apply.
    %   Non-modal. Nothing is labeled until Apply, which hands the rule to ApplyFcn: CellCurator
    %   computes the plan again from the live store and writes it in one transaction (one undo step;
    %   LabelSource "threshold"). The rule, the zones and the cells it leaves alone are
    %   curation.Threshold's (see its help).
    %
    %   d = curation.ThresholdDialog(Name=Value)
    %       DataFcn   fcn() -> struct Ok (a source is open and writable), Why (text, when not Ok),
    %                 Id (which source: what ApplyFcn is given back), Title (which source, as
    %                 text), Key (the source key), T (table with the
    %                 curation.Store columns CellID, State, Excluded, Reviewed, Label, LabelSource,
    %                 Flag, AuditRole, score, rescore, ModelP), Signature (anything that changes when T
    %                 does). Called at open, by refresh() and before Apply.
    %       ApplyFcn  fcn(rule, id) -> struct Applied (logical), Counts (curation.Threshold.plan
    %                 Counts of what was written), Message (text)
    %       CloseFcn  fcn(rule) once, when the window closes (the rule it ended with)
    %       Rule      the rule to start from (curation.Threshold.rule; default: the score's
    %                 defaultCut, Bad below, Good at or above, cells without a label)
    %       Near      a figure to center the window over ([] = MATLAB's default place)
    %       Visible   'on' (default) | 'off' (tests)
    %
    %   The histogram: Show (by current label, by label source, by the label after the rule, all
    %   cells), Style (stacked counts, overlaid outlines, each group scaled to its own total,
    %   cumulative share), Bins (0 = automatic), Log counts. The zones are shaded in the color of
    %   their label; the threshold lines can be dragged, and a click on the histogram moves the
    %   nearer line there. Only the considered cells are drawn (active, not excluded).
    %
    %   Threshold from: Typed or dragged (manual), or a suggestion (curation.Threshold.suggest):
    %   Otsu, valley between two peaks, two-Gaussian mixture (Confidence), percentile (Percent),
    %   best split of a person's labels (Youden; Min labels), precision of a person's labels
    %   (Precision; at least 20 labels on each side). The label methods use only labels a person
    %   gave by looking at the cell (human, confirmed, blind, legacy-qc), never threshold labels.
    %
    %   Test seams (exactly what the controls call):
    %       d.setScore(name), d.setMethod(name), d.setParam(x), d.suggest(), d.setSingle(tf),
    %       d.setThresholds(lo, hi), d.setZone(zone, label), d.setMode(mode), d.setSkipFlagged(tf),
    %       d.setGroup(by), d.setStyle(style), d.setBins(n), d.setLog(tf), d.clickAxes(x),
    %       d.dragLine(which, x) ("lo" | "hi"), d.refresh(force), r = d.apply(), d.close(),
    %       d.handleKey(key) ('escape' closes)
    %   Read-only: Figure, Axes, Rule, Single, Method, Param, Group, Style, Bins, LogY, Data,
    %   Values, Plan, Agreement, Suggestion (LoHi, Info), LastResult, StatusText, PreviewText,
    %   AgreementText, Controls (the control handles by name)
    %
    %   See also curation.Threshold, CellCurator, curation.UiText.

    properties (Constant)
        STYLES = ["stacked" "overlaid" "share" "cumulative"]
        PARAM_DEFAULTS = struct('percentile', 50, 'mixture', 0.9, 'youden', 20, 'precision', 0.95)
        MIN_LABELS = 20
    end

    properties (SetAccess = private)
        Figure = []
        Axes = []
        Rule struct = struct()
        Single logical = true
        Method string = "manual"
        Param double = NaN
        Group string = "label"
        Style string = "stacked"
        Bins double = 0
        LogY logical = false
        Data struct = struct('Ok', false, 'Why', '', 'Id', "", 'Title', "", 'Key', "", 'T', table(), 'Signature', [])
        Values double = zeros(0, 1)
        Plan struct = struct()
        Agreement struct = struct()
        Suggestion struct = struct('LoHi', [NaN NaN], 'Info', struct())
        LastResult struct = struct()
        StatusText char = ''
        PreviewText char = ''
        AgreementText char = ''
        Controls struct = struct()
    end

    properties
        DataFcn = []
        ApplyFcn = []
        CloseFcn = []
    end

    properties (Access = private)
        Done logical = false
        Params struct = curation.ThresholdDialog.PARAM_DEFAULTS
        Lines struct = struct('lo', [], 'hi', [])
        ZonePatches = []
        DragWhich string = ""
    end

    methods
        function obj = ThresholdDialog(opts)
            arguments
                opts.DataFcn = []
                opts.ApplyFcn = []
                opts.CloseFcn = []
                opts.Rule = []
                opts.Near = []
                opts.Visible = 'on'
            end
            obj.DataFcn = opts.DataFcn;
            obj.ApplyFcn = opts.ApplyFcn;
            obj.CloseFcn = opts.CloseFcn;
            obj.Data = obj.readData();
            if isempty(opts.Rule)
                r = curation.Threshold.rule('Score', "rescore");
                t = curation.Threshold.defaultCut("rescore", obj.Data.Key);
                r.Lo = t;
                r.Hi = t;
            else
                r = curation.Threshold.rule(opts.Rule);
            end
            obj.Rule = curation.Threshold.validate(r);
            obj.Single = obj.Rule.Lo == obj.Rule.Hi;
            obj.build(opts.Near, opts.Visible);
            obj.loadValues();
            obj.syncControls();
            obj.recompute(true);
        end

        function delete(obj)
            if ~isempty(obj.Figure) && isvalid(obj.Figure)
                obj.Figure.CloseRequestFcn = '';
                delete(obj.Figure);
            end
        end

        %% ------------------------------------------------------------------ the rule
        function setScore(obj, name)
            name = string(name);
            r = obj.Rule;
            r.Score = name;
            t = curation.Threshold.defaultCut(name, obj.Data.Key);   % another scale: start over
            r.Lo = t;
            r.Hi = t;
            obj.Rule = curation.Threshold.validate(r);
            obj.Single = true;
            obj.loadValues();
            if obj.Method ~= "manual"
                obj.suggest();           % (recomputes)
                return
            end
            obj.syncControls();
            obj.recompute(true);
        end

        function setMethod(obj, name)
            name = lower(string(name));
            if ~ismember(name, ["manual" curation.Threshold.METHODS])
                error('curation:ThresholdDialog:badArgument', 'Unknown method "%s".', name);
            end
            obj.Method = name;
            if name == "manual"
                obj.Param = NaN;
                obj.Suggestion = struct('LoHi', [NaN NaN], 'Info', struct());
                obj.syncControls();
                obj.updatePreview();
                return
            end
            if isfield(obj.Params, char(name))
                obj.Param = obj.Params.(char(name));
            else
                obj.Param = NaN;
            end
            obj.suggest();
        end

        function setParam(obj, x)
            x = double(x);
            if ~isscalar(x) || ~isfinite(x)
                error('curation:ThresholdDialog:badArgument', 'The parameter is one finite number.');
            end
            m = char(obj.Method);
            if ~isfield(obj.Params, m), return; end
            switch m
                case 'percentile', x = min(max(x, 0), 100);
                case 'mixture',    x = min(max(x, 0.5), 0.999);
                case 'youden',     x = max(1, round(x));
                case 'precision',  x = min(max(x, 0.5), 1);
            end
            obj.Params.(m) = x;
            obj.Param = x;
            obj.suggest();
        end

        function lohi = suggest(obj)
            %SUGGEST  The threshold(s) the chosen method finds on the considered cells' values.
            lohi = [NaN NaN];
            if obj.Method == "manual"
                obj.setStatus(curation.UiText.msg('thrManual'));
                return
            end
            cons = obj.consMask();
            v = obj.Values(cons);
            o = struct('MinLabels', curation.ThresholdDialog.MIN_LABELS);
            switch obj.Method
                case "percentile", o.Percent = obj.Param;
                case "mixture",    o.Confidence = obj.Param;
                case "youden",     o.MinLabels = obj.Param;
                case "precision",  o.Precision = obj.Param;
            end
            if any(obj.Method == ["youden" "precision"])
                o.Labels = obj.seenLabels(cons);
            end
            [lohi, info] = curation.Threshold.suggest(obj.Method, v, o);
            obj.Suggestion = struct('LoHi', lohi, 'Info', info);
            name = curation.UiText.thresholdItemName('method', obj.Method);
            if all(isnan(lohi))
                obj.setStatus(curation.UiText.msg('thrSuggestNone', name, char(info.Note)));
                obj.syncControls();
                obj.recompute(true);
                return
            end
            lo = lohi(1);
            hi = lohi(2);
            if isnan(lo), lo = min(obj.Rule.Lo, hi); end      % one side found: keep the other
            if isnan(hi), hi = max(obj.Rule.Hi, lo); end
            obj.Single = lo == hi;
            obj.setRuleThresholds(lo, hi);
            txt = curation.UiText.msg('thrSuggested', name, curation.ThresholdDialog.numText(lo, hi));
            if strlength(info.Note) > 0, txt = [txt ' (' char(info.Note) ')']; end
            obj.setStatus(txt);
            obj.syncControls();
            obj.recompute(true);
        end

        function setSingle(obj, tf)
            obj.Single = logical(tf);
            r = obj.Rule;
            if obj.Single
                r.Hi = r.Lo;
            elseif r.Hi == r.Lo
                % two thresholds: open a middle band around the one there was
                [lo, hi] = obj.defaultBand(r.Lo);
                r.Lo = lo;
                r.Hi = hi;
            end
            obj.Rule = curation.Threshold.validate(r);
            obj.syncControls();
            obj.recompute(true);
        end

        function setThresholds(obj, lo, hi)
            if nargin < 3 || isempty(hi), hi = lo; end
            lo = double(lo);
            hi = double(hi);
            if ~isscalar(lo) || ~isscalar(hi) || ~isfinite(lo) || ~isfinite(hi)
                error('curation:ThresholdDialog:badArgument', 'Thresholds are finite numbers.');
            end
            if obj.Single, hi = lo; end
            obj.setRuleThresholds(min(lo, hi), max(lo, hi));
            obj.syncControls();
            obj.recompute(true);
        end

        function setZone(obj, zone, label)
            zone = lower(string(zone));
            names = struct('below', 'Below', 'middle', 'Middle', 'above', 'Above');
            if ~isfield(names, char(zone))
                error('curation:ThresholdDialog:badArgument', 'A zone is below, middle or above.');
            end
            label = string(label);
            if strcmpi(label, "leave"), label = ""; end
            r = obj.Rule;
            r.(names.(char(zone))) = label;
            obj.Rule = curation.Threshold.validate(r);
            obj.syncControls();
            obj.recompute(true);
        end

        function setMode(obj, mode)
            r = obj.Rule;
            r.Mode = string(mode);
            obj.Rule = curation.Threshold.validate(r);
            obj.syncControls();
            obj.recompute(obj.Group == "result");
        end

        function setSkipFlagged(obj, tf)
            r = obj.Rule;
            r.SkipFlagged = logical(tf);
            obj.Rule = curation.Threshold.validate(r);
            obj.syncControls();
            obj.recompute(obj.Group == "result");
        end

        %% ------------------------------------------------------------------ the histogram
        function setGroup(obj, by)
            by = lower(string(by));
            if ~ismember(by, curation.Threshold.GROUPINGS)
                error('curation:ThresholdDialog:badArgument', 'Unknown grouping "%s".', by);
            end
            obj.Group = by;
            obj.syncControls();
            obj.redraw();
        end

        function setStyle(obj, style)
            style = lower(string(style));
            if ~ismember(style, curation.ThresholdDialog.STYLES)
                error('curation:ThresholdDialog:badArgument', 'Unknown style "%s".', style);
            end
            obj.Style = style;
            obj.syncControls();
            obj.redraw();
        end

        function setBins(obj, n)
            n = round(double(n));
            if ~isscalar(n) || ~isfinite(n) || n < 0
                error('curation:ThresholdDialog:badArgument', 'Bins is 0 (automatic) or a positive number.');
            end
            obj.Bins = min(n, 400);
            obj.syncControls();
            obj.redraw();
        end

        function setLog(obj, tf)
            obj.LogY = logical(tf);
            obj.syncControls();
            obj.redraw();
        end

        function clickAxes(obj, x)
            %CLICKAXES  A click on the histogram at value X: the nearer threshold moves there.
            r = obj.Rule;
            if obj.Single || abs(x - r.Lo) <= abs(x - r.Hi)
                which = "lo";
            else
                which = "hi";
            end
            obj.moveLine(which, x);
            obj.recompute(true);
        end

        function dragLine(obj, which, x)
            %DRAGLINE  A drag of threshold line WHICH ("lo" | "hi") to value X, released there.
            obj.moveLine(string(which), x);
            obj.recompute(true);
        end

        %% ------------------------------------------------------------------ data, apply, close
        function refresh(obj, force)
            %REFRESH  Read the source again (DataFcn); recompute and redraw when it changed.
            if nargin < 2, force = false; end
            if obj.Done, return; end
            D = obj.readData();
            same = isequal(D.Signature, obj.Data.Signature) && D.Id == obj.Data.Id ...
                && D.Title == obj.Data.Title && D.Ok == obj.Data.Ok;
            obj.Data = D;
            if same && ~force, return; end
            obj.loadValues();
            obj.syncControls();
            obj.recompute(true);
        end

        function res = apply(obj)
            %APPLY  Label the cells by the rule (ApplyFcn), on the source as it is now.
            res = struct('Applied', false, 'Counts', struct(), 'Message', '');
            obj.refresh(true);
            M = @curation.UiText.msg;
            if ~obj.Data.Ok
                res.Message = char(obj.Data.Why);
            elseif isempty(fieldnames(obj.Plan)) || obj.Plan.Counts.Changes == 0
                res.Message = M('thrNothing');
            elseif isempty(obj.ApplyFcn)
                res.Message = M('thrNoApply');
            else
                try
                    res = obj.ApplyFcn(obj.Rule, obj.Data.Id);
                catch ME
                    res.Message = M('thrApplyFailed', ME.message);
                end
            end
            if ~isvalid(obj) || obj.Done, return; end
            obj.LastResult = res;
            obj.refresh(true);
            obj.setStatus(res.Message);
        end

        function close(obj)
            if obj.Done, return; end
            obj.Done = true;
            fcn = obj.CloseFcn;
            r = obj.Rule;
            delete(obj);
            if ~isempty(fcn), fcn(r); end
        end

        function handled = handleKey(obj, key)
            handled = true;
            switch char(key)
                case 'escape', obj.close();
                otherwise,     handled = false;
            end
        end
    end

    methods (Access = private)
        %% ------------------------------------------------------------------ building
        function build(obj, near, visible)
            U = @curation.UiText.label;
            W = 1100;
            H = 690;
            f = uifigure('Name', U('thrTitle'), 'Visible', 'off', 'Tag', 'fig:threshold', ...
                'Position', [100 100 W H]);
            if ~isempty(near) && isvalid(near)
                p = near.Position;
                f.Position = [round(p(1) + (p(3) - W) / 2), round(p(2) + (p(4) - H) / 2), W, H];
            end
            f.CloseRequestFcn = @(~, ~) obj.close();
            f.KeyPressFcn = @(~, e) obj.call(@() obj.handleKey(e.Key));
            obj.Figure = f;
            root = uigridlayout(f, [1 2], 'ColumnWidth', {350, '1x'}, 'RowHeight', {'1x'}, ...
                'Padding', [12 12 12 12], 'ColumnSpacing', 16);
            obj.buildRule(root);
            obj.buildPlot(root);
            f.Visible = visible;
        end

        function buildRule(obj, root)
            U = @curation.UiText.label;
            T = @curation.UiText.tip;
            I = @curation.UiText.thresholdItems;
            L = uigridlayout(root, [15 2], 'ColumnWidth', {126, '1x'}, 'Padding', [0 0 0 0], ...
                'RowSpacing', 6, 'ColumnSpacing', 8);
            L.RowHeight = {38, 24, 24, 24, 'fit', 22, 24, 24, 24, 24, 24, 24, 22, '1x', 32};
            L.Layout.Row = 1;
            L.Layout.Column = 1;
            c = struct();
            c.Source = uilabel(L, 'Text', '', 'FontWeight', 'bold', 'WordWrap', 'on', 'Tag', 'lbl:thrSource', ...
                'VerticalAlignment', 'top');
            c.Source.Layout.Row = 1; c.Source.Layout.Column = [1 2];
            obj.rowLabel(L, 2, U('thrScore'));
            [items, data] = I('score');
            c.Score = uidropdown(L, 'Items', items, 'ItemsData', data, 'Tag', 'dd:thrScore', ...
                'ValueChangedFcn', @(s, ~) obj.call(@() obj.setScore(s.Value)));
            c.Score.Layout.Row = 2; c.Score.Layout.Column = 2;
            CellToolkit.setTooltip(c.Score, T('thrScore'));
            obj.rowLabel(L, 3, U('thrMethod'));
            [items, data] = I('method');
            c.Method = uidropdown(L, 'Items', items, 'ItemsData', data, 'Tag', 'dd:thrMethod', ...
                'ValueChangedFcn', @(s, ~) obj.call(@() obj.setMethod(s.Value)));
            c.Method.Layout.Row = 3; c.Method.Layout.Column = 2;
            CellToolkit.setTooltip(c.Method, T('thrMethod'));
            c.ParamName = obj.rowLabel(L, 4, U('thrParamNone'));
            pg = uigridlayout(L, [1 2], 'ColumnWidth', {'1x', 84}, 'RowHeight', {'1x'}, 'Padding', [0 0 0 0], ...
                'ColumnSpacing', 6);
            pg.Layout.Row = 4; pg.Layout.Column = 2;
            c.Param = uieditfield(pg, 'numeric', 'Value', 0, 'ValueDisplayFormat', '%.4g', 'Tag', 'ef:thrParam', ...
                'ValueChangedFcn', @(s, ~) obj.call(@() obj.setParam(s.Value)));
            CellToolkit.setTooltip(c.Param, T('thrParam'));
            c.Suggest = uibutton(pg, 'Text', U('thrSuggest'), 'Tag', 'btn:thrSuggest', ...
                'ButtonPushedFcn', @(~, ~) obj.call(@() obj.suggest()));
            CellToolkit.setTooltip(c.Suggest, T('thrSuggest'));
            c.Note = uilabel(L, 'Text', '', 'WordWrap', 'on', 'FontSize', 11, 'FontColor', [0.35 0.35 0.35], ...
                'Tag', 'lbl:thrNote', 'VerticalAlignment', 'top');
            c.Note.Layout.Row = 5; c.Note.Layout.Column = [1 2];
            c.Single = uicheckbox(L, 'Text', U('thrSingle'), 'Tag', 'cb:thrSingle', ...
                'ValueChangedFcn', @(s, ~) obj.call(@() obj.setSingle(s.Value)));
            c.Single.Layout.Row = 6; c.Single.Layout.Column = [1 2];
            CellToolkit.setTooltip(c.Single, T('thrSingle'));
            c.LoName = obj.rowLabel(L, 7, U('thrLo'));
            c.Lo = uieditfield(L, 'numeric', 'Value', 0, 'ValueDisplayFormat', '%.4g', 'Tag', 'ef:thrLo', ...
                'ValueChangedFcn', @(s, ~) obj.call(@() obj.typedThreshold("lo", s.Value)));
            c.Lo.Layout.Row = 7; c.Lo.Layout.Column = 2;
            CellToolkit.setTooltip(c.Lo, T('thrLo'));
            c.HiName = obj.rowLabel(L, 8, U('thrHi'));
            c.Hi = uieditfield(L, 'numeric', 'Value', 0, 'ValueDisplayFormat', '%.4g', 'Tag', 'ef:thrHi', ...
                'ValueChangedFcn', @(s, ~) obj.call(@() obj.typedThreshold("hi", s.Value)));
            c.Hi.Layout.Row = 8; c.Hi.Layout.Column = 2;
            CellToolkit.setTooltip(c.Hi, T('thrHi'));
            [items, data] = I('zone');
            spec = {'Below', 'below', 'thrBelow', 9; 'Middle', 'middle', 'thrMiddle', 10; 'Above', 'above', 'thrAbove', 11};
            for i = 1:size(spec, 1)
                c.([spec{i, 1} 'Name']) = obj.rowLabel(L, spec{i, 4}, U(spec{i, 3}));
                z = spec{i, 2};
                d = uidropdown(L, 'Items', items, 'ItemsData', data, 'Tag', ['dd:' spec{i, 3}], ...
                    'ValueChangedFcn', @(s, ~) obj.call(@() obj.setZone(z, s.Value)));
                d.Layout.Row = spec{i, 4}; d.Layout.Column = 2;
                CellToolkit.setTooltip(d, T(spec{i, 3}));
                c.(spec{i, 1}) = d;
            end
            obj.rowLabel(L, 12, U('thrMode'));
            [items, data] = I('mode');
            c.Mode = uidropdown(L, 'Items', items, 'ItemsData', data, 'Tag', 'dd:thrMode', ...
                'ValueChangedFcn', @(s, ~) obj.call(@() obj.setMode(s.Value)));
            c.Mode.Layout.Row = 12; c.Mode.Layout.Column = 2;
            CellToolkit.setTooltip(c.Mode, T('thrMode'));
            c.SkipFlagged = uicheckbox(L, 'Text', U('thrSkipFlagged'), 'Tag', 'cb:thrSkipFlagged', ...
                'ValueChangedFcn', @(s, ~) obj.call(@() obj.setSkipFlagged(s.Value)));
            c.SkipFlagged.Layout.Row = 13; c.SkipFlagged.Layout.Column = [1 2];
            CellToolkit.setTooltip(c.SkipFlagged, T('thrSkipFlagged'));
            c.Preview = uilabel(L, 'Text', '', 'WordWrap', 'on', 'VerticalAlignment', 'top', 'FontSize', 12, ...
                'Tag', 'lbl:thrPreview');
            c.Preview.Layout.Row = 14; c.Preview.Layout.Column = [1 2];
            bg = uigridlayout(L, [1 2], 'ColumnWidth', {'1x', 100}, 'RowHeight', {'1x'}, 'Padding', [0 0 0 0], ...
                'ColumnSpacing', 8);
            bg.Layout.Row = 15; bg.Layout.Column = [1 2];
            c.Apply = uibutton(bg, 'Text', U('thrApply'), 'Tag', 'btn:thrApply', 'FontWeight', 'bold', ...
                'ButtonPushedFcn', @(~, ~) obj.call(@() obj.apply()));
            CellToolkit.setTooltip(c.Apply, T('thrApply'));
            c.Close = uibutton(bg, 'Text', U('thrClose'), 'Tag', 'btn:thrClose', ...
                'ButtonPushedFcn', @(~, ~) obj.close());
            CellToolkit.setTooltip(c.Close, T('thrClose'));
            obj.Controls = c;
        end

        function buildPlot(obj, root)
            U = @curation.UiText.label;
            T = @curation.UiText.tip;
            I = @curation.UiText.thresholdItems;
            R = uigridlayout(root, [5 1], 'RowHeight', {26, '1x', 'fit', 'fit', 16}, 'ColumnWidth', {'1x'}, ...
                'Padding', [0 0 0 0], 'RowSpacing', 6);
            R.Layout.Row = 1;
            R.Layout.Column = 2;
            tb = uigridlayout(R, [1 8], 'ColumnWidth', {38, 190, 38, 200, 32, 64, 100, '1x'}, ...
                'RowHeight', {'1x'}, 'Padding', [0 0 0 0], 'ColumnSpacing', 6);
            tb.Layout.Row = 1;
            c = obj.Controls;
            uilabel(tb, 'Text', U('thrShow'), 'HorizontalAlignment', 'right');
            [items, data] = I('group');
            c.Group = uidropdown(tb, 'Items', items, 'ItemsData', data, 'Tag', 'dd:thrGroup', ...
                'ValueChangedFcn', @(s, ~) obj.call(@() obj.setGroup(s.Value)));
            CellToolkit.setTooltip(c.Group, T('thrGroup'));
            uilabel(tb, 'Text', U('thrStyle'), 'HorizontalAlignment', 'right');
            [items, data] = I('style');
            c.Style = uidropdown(tb, 'Items', items, 'ItemsData', data, 'Tag', 'dd:thrStyle', ...
                'ValueChangedFcn', @(s, ~) obj.call(@() obj.setStyle(s.Value)));
            CellToolkit.setTooltip(c.Style, T('thrStyle'));
            uilabel(tb, 'Text', U('thrBins'), 'HorizontalAlignment', 'right');
            c.Bins = uispinner(tb, 'Limits', [0 400], 'Step', 10, 'Value', 0, 'RoundFractionalValues', 'on', ...
                'Tag', 'sp:thrBins', 'ValueChangedFcn', @(s, ~) obj.call(@() obj.setBins(s.Value)));
            CellToolkit.setTooltip(c.Bins, T('thrBins'));
            c.Log = uicheckbox(tb, 'Text', U('thrLog'), 'Tag', 'cb:thrLog', ...
                'ValueChangedFcn', @(s, ~) obj.call(@() obj.setLog(s.Value)));
            CellToolkit.setTooltip(c.Log, T('thrLog'));
            ax = uiaxes(R, 'Tag', 'ax:thrHist');
            ax.Layout.Row = 2;
            try ax.Toolbar.Visible = 'off'; catch, end
            try disableDefaultInteractivity(ax); catch, end
            ax.ButtonDownFcn = @(~, ~) obj.call(@() obj.onAxesClick());
            box(ax, 'on');
            obj.Axes = ax;
            c.Agreement = uilabel(R, 'Text', '', 'WordWrap', 'on', 'FontSize', 11, 'Tag', 'lbl:thrAgreement', ...
                'VerticalAlignment', 'top');
            c.Agreement.Layout.Row = 3;
            c.Status = uilabel(R, 'Text', '', 'WordWrap', 'on', 'FontSize', 11, 'FontColor', [0.15 0.3 0.55], ...
                'Tag', 'lbl:thrStatus', 'VerticalAlignment', 'top');
            c.Status.Layout.Row = 4;
            h = uilabel(R, 'Text', U('thrHint'), 'FontSize', 10, 'FontColor', [0.4 0.4 0.4], 'Tag', 'lbl:thrHint');
            h.Layout.Row = 5;
            obj.Controls = c;
        end

        function h = rowLabel(~, g, row, txt)
            h = uilabel(g, 'Text', txt, 'HorizontalAlignment', 'right');
            h.Layout.Row = row;
            h.Layout.Column = 1;
        end

        function call(obj, fcn)
            %CALL  Run a control callback: a failure goes to the status line, never a dialog.
            try
                fcn();
            catch ME
                if isvalid(obj) && ~obj.Done
                    obj.setStatus(curation.UiText.msg('thrError', ME.message));
                end
            end
        end

        %% ------------------------------------------------------------------ state
        function D = readData(obj)
            D = struct('Ok', false, 'Why', curation.UiText.msg('thrNoSource'), 'Id', "", 'Title', "", ...
                'Key', "", 'T', table(), 'Signature', []);
            if isempty(obj.DataFcn), return; end
            S = obj.DataFcn();
            for f = fieldnames(S)'
                D.(f{1}) = S.(f{1});
            end
            D.Id = string(D.Id);
            D.Title = string(D.Title);
            D.Key = string(D.Key);
            D.Ok = logical(D.Ok);
            if ~istable(D.T), D.T = table(); end
        end

        function loadValues(obj)
            T = obj.Data.T;
            if height(T) == 0
                obj.Values = zeros(0, 1);
            else
                obj.Values = curation.Threshold.values(T, obj.Rule.Score, obj.Data.Key);
            end
        end

        function m = consMask(obj)
            T = obj.Data.T;
            n = height(T);
            if n == 0, m = false(0, 1); return; end
            st = repmat("active", n, 1);
            if ismember('State', T.Properties.VariableNames), st = string(T.State); end
            ex = false(n, 1);
            if ismember('Excluded', T.Properties.VariableNames), ex = logical(T.Excluded); end
            m = st == "active" & ~ex;
        end

        function lab = seenLabels(obj, rows)
            %SEENLABELS  A person's label where the person looked at the cell, else "" (ROWS: mask).
            T = obj.Data.T(rows, :);
            lab = strings(height(T), 1);
            if height(T) == 0 || ~all(ismember({'Label', 'LabelSource', 'Reviewed'}, T.Properties.VariableNames))
                return
            end
            m = logical(T.Reviewed) & ismember(string(T.LabelSource), curation.Threshold.SEEN_SOURCES);
            lab(m) = string(T.Label(m));
        end

        function setRuleThresholds(obj, lo, hi)
            r = obj.Rule;
            r.Lo = lo;
            r.Hi = hi;
            obj.Rule = curation.Threshold.validate(r);
        end

        function [lo, hi] = defaultBand(obj, t)
            %DEFAULTBAND  Two thresholds around T: a tenth of the values' range on each side.
            v = obj.Values(obj.consMask());
            v = v(isfinite(v));
            w = 0.1;
            if numel(v) >= 2 && max(v) > min(v), w = 0.1 * (max(v) - min(v)); end
            lo = t - w;
            hi = t + w;
        end

        function typedThreshold(obj, which, x)
            r = obj.Rule;
            if obj.Single
                obj.setThresholds(x, x);
            elseif which == "lo"
                obj.setThresholds(x, max(x, r.Hi));
            else
                obj.setThresholds(min(x, r.Lo), x);
            end
        end

        function moveLine(obj, which, x)
            x = double(x);
            if ~isfinite(x), return; end
            r = obj.Rule;
            if obj.Single
                lo = x; hi = x;
            elseif which == "lo"
                lo = min(x, r.Hi); hi = r.Hi;
            else
                lo = r.Lo; hi = max(x, r.Lo);
            end
            obj.setRuleThresholds(lo, hi);
            obj.syncControls();
        end

        function recompute(obj, redrawAll)
            if nargin < 2, redrawAll = true; end
            T = obj.Data.T;
            if height(T) == 0
                obj.Plan = struct();
                obj.Agreement = struct();
            else
                obj.Plan = curation.Threshold.plan(T, obj.Values, obj.Rule);
                obj.Agreement = curation.Threshold.agreement(T, obj.Values, obj.Rule);
            end
            obj.updatePreview();
            if redrawAll
                obj.redraw();
            else
                obj.updateLines();
            end
        end

        function setStatus(obj, txt)
            obj.StatusText = char(txt);
            c = obj.Controls;
            if isfield(c, 'Status') && isvalid(c.Status), c.Status.Text = obj.StatusText; end
        end

        %% ------------------------------------------------------------------ controls from state
        function syncControls(obj)
            c = obj.Controls;
            if ~isfield(c, 'Score') || ~isvalid(c.Score), return; end
            U = @curation.UiText.label;
            r = obj.Rule;
            D = obj.Data;
            M = @curation.UiText.msg;
            if D.Ok
                cons = obj.consMask();
                c.Source.Text = M('thrSource', char(D.Title), curation.ThresholdDialog.fmtInt(nnz(cons)));
            elseif strlength(D.Title) > 0
                c.Source.Text = [char(D.Title) ': ' char(D.Why)];
            else
                c.Source.Text = char(D.Why);
            end
            obj.setValue(c.Score, char(r.Score));
            obj.setValue(c.Method, char(obj.Method));
            hasParam = isfield(obj.Params, char(obj.Method));
            c.Param.Enable = matlab.lang.OnOffSwitchState(hasParam && D.Ok);
            c.Suggest.Enable = matlab.lang.OnOffSwitchState(obj.Method ~= "manual" && D.Ok);
            if hasParam
                c.ParamName.Text = U(curation.ThresholdDialog.paramLabel(obj.Method));
                if isfinite(obj.Param) && c.Param.Value ~= obj.Param, c.Param.Value = obj.Param; end
            else
                c.ParamName.Text = U('thrParamNone');
            end
            note = '';
            if obj.Method ~= "manual" && isfield(obj.Suggestion, 'Info') && isfield(obj.Suggestion.Info, 'Note')
                note = curation.ThresholdDialog.suggestionText(obj.Suggestion);
            end
            c.Note.Text = note;
            c.Single.Value = obj.Single;
            if c.Lo.Value ~= r.Lo, c.Lo.Value = r.Lo; end
            if c.Hi.Value ~= r.Hi, c.Hi.Value = r.Hi; end
            c.Hi.Enable = matlab.lang.OnOffSwitchState(~obj.Single);
            c.Middle.Enable = matlab.lang.OnOffSwitchState(~obj.Single);
            if obj.Single
                c.LoName.Text = U('thrLoOne');
                c.BelowName.Text = U('thrBelowOne');
                c.AboveName.Text = U('thrAboveOne');
            else
                c.LoName.Text = U('thrLo');
                c.BelowName.Text = U('thrBelow');
                c.AboveName.Text = U('thrAbove');
            end
            obj.setValue(c.Below, curation.ThresholdDialog.zoneValue(r.Below));
            obj.setValue(c.Middle, curation.ThresholdDialog.zoneValue(r.Middle));
            obj.setValue(c.Above, curation.ThresholdDialog.zoneValue(r.Above));
            obj.setValue(c.Mode, char(r.Mode));
            c.SkipFlagged.Value = r.SkipFlagged;
            obj.setValue(c.Group, char(obj.Group));
            obj.setValue(c.Style, char(obj.Style));
            if c.Bins.Value ~= obj.Bins, c.Bins.Value = obj.Bins; end
            c.Log.Value = obj.LogY;
            c.Log.Enable = matlab.lang.OnOffSwitchState(obj.Style ~= "cumulative");
        end

        function setValue(~, h, v)
            if ~isequal(h.Value, v), h.Value = v; end
        end

        function updatePreview(obj)
            c = obj.Controls;
            M = @curation.UiText.msg;
            F = @curation.ThresholdDialog.fmtInt;
            D = obj.Data;
            if ~D.Ok || isempty(fieldnames(obj.Plan))
                obj.PreviewText = char(D.Why);
                obj.AgreementText = '';
                obj.setApply(0, false);
            else
                P = obj.Plan;
                k = P.Counts;
                lines = strings(0, 1);
                if k.Considered - k.NoScore == 0
                    lines(end + 1) = M('thrNoValues', curation.UiText.thresholdItemName('score', obj.Rule.Score));
                elseif k.Changes == 0
                    lines(end + 1) = M('thrNone');
                else
                    lines(end + 1) = M('thrWill', F(k.Changes), F(k.Good), F(k.Bad), F(k.Uncertain));
                end
                lines(end + 1) = M('thrZones', obj.zoneText());
                left = [curation.ThresholdDialog.part(k.Labeled, 'thrPartLabeled'), ...
                    curation.ThresholdDialog.part(k.Same, 'thrPartSame'), ...
                    curation.ThresholdDialog.part(k.Left, 'thrPartLeft'), ...
                    curation.ThresholdDialog.part(k.Flagged, 'thrPartFlagged'), ...
                    curation.ThresholdDialog.part(k.Audit, 'thrPartAudit'), ...
                    curation.ThresholdDialog.part(k.NoScore, 'thrPartNoScore')];
                if ~isempty(left)
                    lines(end + 1) = M('thrLeftAlone', char(strjoin(left, ', ')));
                end
                if k.Replaced > 0
                    R = P.ReplacedBy;
                    parts = strings(0, 1);
                    for i = 1:min(height(R), 6)
                        parts(end + 1) = M('thrReplacedItem', F(R.N(i)), R.OldLabel(i), ...
                            R.OldSource(i), R.NewLabel(i)); %#ok<AGROW>
                    end
                    if height(R) > 6, parts(end + 1) = curation.UiText.ELLIPSIS; end
                    lines(end + 1) = M('thrReplaces', F(k.Replaced), char(strjoin(parts, ', ')));
                elseif obj.Rule.Mode == "replace"
                    lines(end + 1) = M('thrNoReplace');
                end
                obj.PreviewText = char(strjoin(lines, newline));
                obj.AgreementText = obj.agreementText();
                obj.setApply(k.Changes, true);
            end
            if isfield(c, 'Preview') && isvalid(c.Preview)
                c.Preview.Text = obj.PreviewText;
                c.Agreement.Text = obj.AgreementText;
            end
        end

        function setApply(obj, n, ok)
            c = obj.Controls;
            if ~isfield(c, 'Apply') || ~isvalid(c.Apply), return; end
            U = @curation.UiText.label;
            on = ok && n > 0;
            if on
                c.Apply.Text = U('thrApplyN', curation.ThresholdDialog.fmtInt(n));
                t = curation.UiText.tip('thrApply');
            else
                c.Apply.Text = U('thrApply');
                if ~obj.Data.Ok
                    why = char(obj.Data.Why);
                else
                    why = curation.UiText.msg('thrNothingWhy');
                end
                t = curation.UiText.disabled('thrApply', why);
            end
            c.Apply.Enable = matlab.lang.OnOffSwitchState(on);
            if ~strcmp(c.Apply.Tooltip, t), CellToolkit.setTooltip(c.Apply, t); end
        end

        function s = zoneText(obj)
            r = obj.Rule;
            k = obj.Plan.Counts.ZoneN;
            F = @curation.ThresholdDialog.fmtInt;
            g = @(x) sprintf('%.4g', x);
            act = @(L) curation.ThresholdDialog.actionText(L);
            M = @curation.UiText.msg;
            if obj.Single
                s = M('thrZonesOne', g(r.Lo), F(k.below), act(r.Below), F(k.above), act(r.Above));
            else
                s = M('thrZonesTwo', g(r.Lo), F(k.below), act(r.Below), g(r.Lo), g(r.Hi), F(k.middle), ...
                    act(r.Middle), g(r.Hi), F(k.above), act(r.Above));
            end
        end

        function s = agreementText(obj)
            A = obj.Agreement;
            M = @curation.UiText.msg;
            F = @curation.ThresholdDialog.fmtInt;
            P = @(x) sprintf('%.1f%%', 100 * x);
            if isempty(fieldnames(A)) || A.N == 0
                s = M('thrAgreeNone');
                return
            end
            s = M('thrAgree', F(A.Agree), F(A.N), P(A.Rate), P(A.Lo), P(A.Hi));
            if A.BlindN > 0
                s = [s M('thrAgreeBlind', F(A.BlindAgree), F(A.BlindN), P(A.BlindRate), P(A.BlindLo), P(A.BlindHi))];
            end
            Z = A.Zones;
            parts = strings(0, 1);
            for i = 1:height(Z)
                if Z.N(i) == 0, continue; end
                parts(end + 1) = M('thrAgreeZoneItem', Z.Label(i), F(Z.Agree(i)), F(Z.N(i))); %#ok<AGROW>
            end
            if ~isempty(parts), s = [s M('thrAgreeZones', char(strjoin(parts, ', ')))]; end
            s = [s M('thrAgreeCaveat')];
        end

        %% ------------------------------------------------------------------ drawing
        function redraw(obj)
            ax = obj.Axes;
            if isempty(ax) || ~isvalid(ax), return; end
            cla(ax);
            obj.Lines = struct('lo', [], 'hi', []);
            obj.ZonePatches = [];
            hold(ax, 'on');
            cleanup = onCleanup(@() hold(ax, 'off'));
            T = obj.Data.T;
            v = obj.Values;
            ok = height(T) > 0 && ~isempty(fieldnames(obj.Plan));
            if ok
                g = curation.Threshold.groupOf(T, obj.Group, obj.Plan);
                names = curation.Threshold.groupNames(obj.Group);
                m = g ~= "" & isfinite(v);
                ok = any(m);
            end
            if ~ok
                ax.YScale = 'linear';
                ax.XLim = [0 1];
                ax.YLim = [0 1];
                text(ax, 0.5, 0.5, curation.UiText.msg('thrNoPlot'), 'HorizontalAlignment', 'center', ...
                    'Color', [0.4 0.4 0.4], 'HitTest', 'off', 'PickableParts', 'none');
                legend(ax, 'off');
                xlabel(ax, '');
                ylabel(ax, '');
                return
            end
            r = obj.Rule;
            e = curation.Threshold.edges(v(m), obj.Bins);
            xl = [min([e(1) r.Lo]) max([e(end) r.Hi])];
            pad = 0.02 * diff(xl);
            if pad <= 0, pad = 0.5; end
            xl = xl + [-pad pad];
            cum = obj.Style == "cumulative";
            logY = obj.LogY && ~cum;
            N = curation.Threshold.histCounts(v(m), g(m), e, names);
            tot = sum(N, 1);
            switch obj.Style
                case "stacked"
                    Y = cumsum(N, 2);
                    ymax = max(Y(:, end));
                    ylab = curation.UiText.msg('thrYCount');
                case "overlaid"
                    Y = N;
                    ymax = max(N(:));
                    ylab = curation.UiText.msg('thrYCount');
                case "share"
                    Y = N ./ max(tot, 1);
                    ymax = max(Y(:));
                    ylab = curation.UiText.msg('thrYShare');
                case "cumulative"
                    Y = [];
                    ymax = 1;
                    ylab = curation.UiText.msg('thrYCumulative');
            end
            if ~(ymax > 0), ymax = 1; end
            if logY
                if obj.Style == "share"
                    pos = Y(Y > 0);
                    fl = min(pos) / 2;
                else
                    fl = 0.8;
                end
                yl = [fl, ymax * 1.6];
                ax.YScale = 'log';
            else
                fl = 0;
                yl = [0, ymax * 1.08];
                ax.YScale = 'linear';
            end
            ax.XLim = xl;
            ax.YLim = yl;
            % zones, behind everything
            obj.ZonePatches = gobjects(1, 3);
            zl = {[xl(1) r.Lo], [r.Lo r.Hi], [r.Hi xl(2)]};
            labs = [r.Below r.Middle r.Above];
            for i = 1:3
                col = curation.ThresholdDialog.labelColor(labs(i));
                a = 0.10;
                if isempty(col), col = [1 1 1]; a = 0; end
                xz = zl{i};
                obj.ZonePatches(i) = patch(ax, 'XData', [xz(1) xz(2) xz(2) xz(1)], 'YData', [yl(1) yl(1) yl(2) yl(2)], ...
                    'FaceColor', col, 'FaceAlpha', a, 'EdgeColor', 'none', 'HitTest', 'off', ...
                    'PickableParts', 'none');
            end
            % the groups
            hs = gobjects(0);
            shown = strings(0, 1);
            for j = 1:numel(names)
                if tot(j) == 0, continue; end
                col = curation.ThresholdDialog.groupColor(names(j));
                switch obj.Style
                    case "stacked"
                        if j == 1, y0 = zeros(size(Y, 1), 1); else, y0 = Y(:, j - 1); end
                        y1 = Y(:, j);
                        if logY, y0 = max(y0, fl); end
                        k = find(y1 > y0);
                        if isempty(k), continue; end
                        X = [e(k); e(k + 1); e(k + 1); e(k)];
                        YY = [y0(k)'; y0(k)'; y1(k)'; y1(k)'];
                        h = patch(ax, 'XData', X, 'YData', YY, 'FaceColor', col, 'EdgeColor', [1 1 1], ...
                            'LineWidth', 0.25, 'HitTest', 'off', 'PickableParts', 'none');
                    case {"overlaid", "share"}
                        y = Y(:, j)';
                        xs = [e(1), reshape([e(1:end - 1); e(2:end)], 1, []), e(end)];
                        ys = [fl, reshape([y; y], 1, []), fl];
                        if logY, ys = max(ys, fl); end
                        h = line(ax, xs, ys, 'Color', col, 'LineWidth', 1.6, 'HitTest', 'off', ...
                            'PickableParts', 'none');
                    case "cumulative"
                        x = sort(v(m & g == names(j)));
                        n = numel(x);
                        xs = [xl(1); repelem(x(:), 2); xl(2)];
                        ys = [0; reshape([(0:n - 1); (1:n)] / n, [], 1); 1];
                        h = line(ax, xs, ys, 'Color', col, 'LineWidth', 1.6, 'HitTest', 'off', ...
                            'PickableParts', 'none');
                end
                hs(end + 1) = h; %#ok<AGROW>
                shown(end + 1) = names(j) + " (" + curation.ThresholdDialog.fmtInt(tot(j)) + ")"; %#ok<AGROW>
            end
            % the threshold lines, on top (they take the clicks)
            lw = 2;
            obj.Lines.lo = line(ax, [r.Lo r.Lo], yl, 'Color', [0.1 0.1 0.1], 'LineWidth', lw, ...
                'Tag', 'line:thrLo', 'ButtonDownFcn', @(~, ~) obj.call(@() obj.startDrag("lo")));
            if ~obj.Single
                obj.Lines.hi = line(ax, [r.Hi r.Hi], yl, 'Color', [0.1 0.1 0.1], 'LineWidth', lw, ...
                    'LineStyle', '--', 'Tag', 'line:thrHi', 'ButtonDownFcn', @(~, ~) obj.call(@() obj.startDrag("hi")));
            end
            if ~isempty(hs)
                lg = legend(ax, hs, cellstr(shown), 'Location', 'northeast', 'AutoUpdate', 'off', ...
                    'Interpreter', 'none');
                try lg.Box = 'off'; catch, end
            else
                legend(ax, 'off');
            end
            xlabel(ax, curation.UiText.thresholdItemName('score', r.Score), 'Interpreter', 'none');
            ylabel(ax, ylab, 'Interpreter', 'none');
        end

        function updateLines(obj)
            %UPDATELINES  The threshold lines and zones moved (a drag): no new histogram.
            r = obj.Rule;
            L = obj.Lines;
            if ~isempty(L.lo) && isvalid(L.lo), L.lo.XData = [r.Lo r.Lo]; end
            if ~isempty(L.hi) && isvalid(L.hi), L.hi.XData = [r.Hi r.Hi]; end
            Z = obj.ZonePatches;
            if numel(Z) == 3 && all(isvalid(Z))
                xl = obj.Axes.XLim;
                zl = {[xl(1) r.Lo], [r.Lo r.Hi], [r.Hi xl(2)]};
                for i = 1:3
                    Z(i).XData = [zl{i}(1) zl{i}(2) zl{i}(2) zl{i}(1)];
                end
            end
        end

        function onAxesClick(obj)
            p = obj.Axes.CurrentPoint;
            obj.clickAxes(p(1, 1));
        end

        function startDrag(obj, which)
            obj.DragWhich = which;
            f = obj.Figure;
            f.WindowButtonMotionFcn = @(~, ~) obj.call(@() obj.dragMotion());
            f.WindowButtonUpFcn = @(~, ~) obj.call(@() obj.dragEnd());
        end

        function dragMotion(obj)
            if obj.DragWhich == "", return; end
            p = obj.Axes.CurrentPoint;
            xl = obj.Axes.XLim;
            x = min(max(p(1, 1), xl(1)), xl(2));
            obj.moveLine(obj.DragWhich, x);
            obj.recompute(false);
        end

        function dragEnd(obj)
            f = obj.Figure;
            f.WindowButtonMotionFcn = '';
            f.WindowButtonUpFcn = '';
            if obj.DragWhich == "", return; end
            obj.DragWhich = "";
            obj.recompute(true);
        end
    end

    methods (Static)
        function c = groupColor(name)
            %GROUPCOLOR  Color (0-1) of a histogram group (curation.Threshold.groupNames).
            C = curation.UiText.colors();
            switch char(name)
                case 'Good',        c = C.Good / 255;
                case 'Bad',         c = C.Bad / 255;
                case 'Uncertain',   c = C.Uncertain / 255;
                case 'Not labeled', c = C.Unreviewed / 255;
                case 'One by one',  c = [86 180 233] / 255;
                case 'On pages',    c = [230 159 0] / 255;
                case 'Threshold',   c = [204 121 167] / 255;
                otherwise,          c = [0.35 0.35 0.35];
            end
        end

        function c = labelColor(label)
            %LABELCOLOR  Zone color of a label ([] for "": the zone is left as it is).
            C = curation.UiText.colors();
            switch char(label)
                case 'Good',      c = C.Good / 255;
                case 'Bad',       c = C.Bad / 255;
                case 'Uncertain', c = C.Uncertain / 255;
                otherwise,        c = [];
            end
        end
    end

    methods (Static, Hidden)
        function s = fmtInt(n)
            s = regexprep(sprintf('%d', round(double(n))), '(\d)(?=(\d{3})+$)', '$1,');
        end

        function s = numText(lo, hi)
            if lo == hi
                s = sprintf('%.4g', lo);
            else
                s = curation.UiText.msg('thrRange', sprintf('%.4g', lo), sprintf('%.4g', hi));
            end
        end

        function s = actionText(label)
            if label == ""
                s = curation.UiText.msg('thrLeaveAction');
            else
                s = char(label);
            end
        end

        function v = zoneValue(label)
            %ZONEVALUE  The zone dropdown's value of a zone label ('leave' for "").
            if label == "", v = 'leave'; else, v = char(label); end
        end

        function p = part(n, id)
            if n > 0
                p = string(curation.UiText.msg(id, curation.ThresholdDialog.fmtInt(n)));
            else
                p = strings(1, 0);
            end
        end

        function id = paramLabel(method)
            switch char(method)
                case 'percentile', id = 'thrParamPercent';
                case 'mixture',    id = 'thrParamConfidence';
                case 'youden',     id = 'thrParamMinLabels';
                case 'precision',  id = 'thrParamPrecision';
                otherwise,         id = 'thrParamNone';
            end
        end

        function s = suggestionText(S)
            info = S.Info;
            s = '';
            if ~isfield(info, 'Method'), return; end
            g = @(x) sprintf('%.4g', x);
            switch char(info.Method)
                case 'mixture'
                    if isfield(info, 'Means') && all(isfinite(info.Means))
                        s = curation.UiText.msg('thrNoteMixture', g(info.Means(1)), g(info.Sds(1)), ...
                            sprintf('%.0f%%', 100 * info.Weights(1)), g(info.Means(2)), g(info.Sds(2)), ...
                            sprintf('%.0f%%', 100 * info.Weights(2)));
                    end
                case 'youden'
                    if isfield(info, 'J') && isfinite(info.J)
                        s = curation.UiText.msg('thrNoteYouden', sprintf('%.2f', info.J), ...
                            sprintf('%.0f%%', 100 * info.Sensitivity), sprintf('%.0f%%', 100 * info.Specificity));
                    end
            end
            if strlength(string(info.Note)) > 0
                if isempty(s), s = char(info.Note); else, s = [s '; ' char(info.Note)]; end
            end
        end
    end
end
