import { LightningElement } from 'lwc';
import LightningConfirm from 'lightning/confirm';
import PurgeApproversModal from 'c/purgeApproversModal';
import PurgeSampleModal from 'c/purgeSampleModal';
import getApprovers from '@salesforce/apex/PurgeController.getApprovers';
import { NavigationMixin } from 'lightning/navigation';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getContext from '@salesforce/apex/PurgeController.getContext';
import getFields from '@salesforce/apex/PurgeController.getFields';
import getPolicies from '@salesforce/apex/PurgeController.getPolicies';
import getRuns from '@salesforce/apex/PurgeController.getRuns';
import getSample from '@salesforce/apex/PurgeController.getSample';
import savePolicy from '@salesforce/apex/PurgeController.savePolicy';
import startDryRun from '@salesforce/apex/PurgeController.startDryRun';
import approveRun from '@salesforce/apex/PurgeController.approveRun';
import cancelRun from '@salesforce/apex/PurgeController.cancelRun';
import setSchedule from '@salesforce/apex/PurgeController.setSchedule';

const POLL_INTERVAL = 5000;
const NEW_POLICY = 'new';
const ALL = 'all';
const NO_RUN_FILTERS = { status: ALL, origin: ALL, object: ALL };
const TAB_CONFIGURE = 'configure';
const TAB_TRACK = 'track';
const RUNNING = ['Counting', 'Deleting'];
const BADGES = {
    AwaitingApproval: 'slds-theme_warning',
    Completed: 'slds-theme_success',
    CompletedWithErrors: 'slds-theme_error',
    Failed: 'slds-theme_error',
    Expired: 'slds-badge_inverse'
};

const EQUALITY = [
    { label: 'igual a', value: 'eq' },
    { label: 'diferente de', value: 'ne' }
];
const BLANK = [
    { label: 'está vazio', value: 'blank' },
    { label: 'não está vazio', value: 'notBlank' }
];
const RANGE = [
    { label: 'menor que', value: 'lt' },
    { label: 'menor ou igual a', value: 'lte' },
    { label: 'maior que', value: 'gt' },
    { label: 'maior ou igual a', value: 'gte' }
];
const OPERATORS = {
    text: [...EQUALITY, { label: 'contém', value: 'contains' }, ...BLANK],
    picklist: [...EQUALITY, ...BLANK],
    id: [...EQUALITY, ...BLANK],
    boolean: EQUALITY,
    number: [...EQUALITY, ...RANGE, ...BLANK],
    date: [...EQUALITY, ...RANGE, ...BLANK],
    datetime: [...EQUALITY, ...RANGE, ...BLANK]
};
const BOOLEAN_OPTIONS = [
    { label: 'Verdadeiro', value: 'true' },
    { label: 'Falso', value: 'false' }
];
const ORIGIN_OPTIONS = [
    { label: 'Todas', value: ALL },
    { label: 'Manual', value: 'manual' },
    { label: 'Automática', value: 'scheduled' }
];
const INPUT_TYPES = { number: 'number', date: 'date', datetime: 'datetime' };

export default class PurgeManager extends NavigationMixin(LightningElement) {
    isLoading = true;
    canOperate = false;
    canApprove = false;
    isDirty = false;
    activeTab = TAB_CONFIGURE;
    nextScheduledRun;
    objects = [];
    configurationErrors = [];
    fields = [];
    policies = [];
    runs = [];
    pageNumber = 1;
    pageSize = 10;
    totalPages = 1;
    totalRuns = 0;
    pendingApprovals = 0;
    originOptions = ORIGIN_OPTIONS;
    runStatuses = [];
    runObjects = [];
    runFilters = NO_RUN_FILTERS;
    runsRequest = 0;
    filterKey = 0;
    pollTimer;

    policyId = NEW_POLICY;
    form = this.emptyForm();
    filters = [];

    connectedCallback() {
        this.load();
    }

    disconnectedCallback() {
        clearTimeout(this.pollTimer);
    }

    async load() {
        await this.run(async () => {
            const context = await getContext();
            this.canOperate = context.canOperate;
            this.canApprove = context.canApprove;
            this.objects = this.sortByLabel(context.objects);
            this.configurationErrors = context.configurationErrors;
            this.nextScheduledRun = context.nextScheduledRun;
            this.runStatuses = context.runStatuses;
            if (this.canOperate) {
                this.policies = await getPolicies();
                await this.refreshRuns();
            }
        });
    }

    get showNoAccess() {
        return !this.isLoading && !this.canOperate;
    }

    get hasConfigurationErrors() {
        return this.configurationErrors.length > 0;
    }

    get policyOptions() {
        return [
            { label: '+ Nova política', value: NEW_POLICY },
            ...this.policies.map((policy) => ({
                label: policy.IsScheduled__c ? `${policy.Name} (automática)` : policy.Name,
                value: policy.Id
            }))
        ];
    }

    get selectedPolicy() {
        return this.policies.find((policy) => policy.Id === this.policyId);
    }

    get isScheduled() {
        return Boolean(this.selectedPolicy?.IsScheduled__c);
    }

    get scheduleText() {
        if (!this.isScheduled) {
            return 'Desativada. Depois de simular, um aprovador pode ativar a exclusão diária.';
        }
        const next = this.nextScheduledRun
            ? new Date(this.nextScheduledRun).toLocaleString('pt-BR', { dateStyle: 'short', timeStyle: 'short' })
            : 'indisponível, verifique o horário configurado';
        return `Ativada por ${this.selectedPolicy.ScheduledBy__r?.Name}. Próxima execução: ${next}.`;
    }

    get scheduleButtonLabel() {
        return this.isScheduled ? 'Desativar' : 'Ativar execução diária';
    }

    get showScheduleButton() {
        return this.isScheduled || this.canApprove;
    }

    get isScheduleDisabled() {
        return this.isLoading || this.isDirty;
    }

    get selectedObject() {
        return this.objects.find((item) => item.value === this.form.objectApiName);
    }

    get minRetentionDays() {
        return this.selectedObject?.minRetentionDays ?? 1;
    }

    get retentionHelp() {
        return `Exclui somente registros criados há mais tempo que isso. Mínimo: ${this.minRetentionDays} dias.`;
    }

    get cascadeWarning() {
        const children = this.selectedObject?.cascadeChildren ?? [];
        return children.length ? `Também serão excluídos os registros filhos de: ${children.join(', ')}.` : null;
    }

    get isFilterDisabled() {
        return !this.fields.length;
    }

    get filterRows() {
        return this.filters.map((filter) => {
            const field = this.fields.find((item) => item.value === filter.field);
            const kind = field?.kind;
            const needsValue = kind && !['blank', 'notBlank'].includes(filter.operator);
            const isChoice = kind === 'picklist' || kind === 'boolean';
            return {
                ...filter,
                operators: OPERATORS[kind] ?? [],
                options: kind === 'boolean' ? BOOLEAN_OPTIONS : field?.options,
                inputType: INPUT_TYPES[kind] ?? 'text',
                showChoice: needsValue && isChoice,
                showInput: needsValue && !isChoice
            };
        });
    }

    get hasNoFilters() {
        return this.filters.length === 0;
    }

    get summaryText() {
        if (!this.selectedObject || !this.form.retentionDays) {
            return null;
        }
        const conditions = this.filterRows.map((row) => this.describeFilter(row));
        const complete = conditions.filter(Boolean);
        const suffix = complete.length ? `, com ${complete.join(' e ')}` : '';
        const pending = complete.length < conditions.length ? ' Há filtros incompletos.' : '';
        return (
            `exclui registros de ${this.selectedObject.label} criados há mais de ` +
            `${this.form.retentionDays} dias${suffix}.${pending}`
        );
    }

    describeFilter(row) {
        const field = this.fields.find((item) => item.value === row.field);
        const operator = row.operators.find((item) => item.value === row.operator);
        const needsValue = row.showChoice || row.showInput;
        if (!field || !operator || (needsValue && !row.value)) {
            return null;
        }
        const label = field.label.replace(/ \([^()]*\)$/, '');
        return needsValue ? `${label} ${operator.label} ${this.formatFilterValue(row)}` : `${label} ${operator.label}`;
    }

    formatFilterValue(row) {
        if (row.showChoice) {
            return row.options?.find((item) => item.value === row.value)?.label ?? row.value;
        }
        if (row.inputType === 'date') {
            return row.value.split('-').reverse().join('/');
        }
        if (row.inputType === 'datetime') {
            return new Date(row.value).toLocaleString('pt-BR', { dateStyle: 'short', timeStyle: 'short' });
        }
        return row.value;
    }

    get runRows() {
        return this.runs.map((run) => {
            const isRunning = RUNNING.includes(run.Status__c);
            const isWaiting = run.Status__c === 'AwaitingApproval';
            return {
                id: run.Id,
                name: run.Name,
                url: `/${run.Id}`,
                policy: run.Policy__r?.Name,
                object: run.ObjectApiName__c,
                origin: run.IsScheduled__c ? 'Automática' : 'Manual',
                query: run.Query__c,
                status: run.statusLabel ?? run.Status__c,
                badgeClass: BADGES[run.Status__c],
                matched: run.MatchedCount__c,
                deleted: run.DeletedCount__c,
                failed: run.FailedCount__c,
                errors: run.ErrorSummary__c,
                createdBy: run.CreatedBy?.Name,
                approvedBy: run.ApprovedBy__r?.Name,
                canSample: isWaiting,
                canApprove: isWaiting && this.canApprove,
                canCancel: isWaiting || isRunning
            };
        });
    }

    get trackLabel() {
        return this.pendingApprovals > 0 ? `Acompanhar (${this.pendingApprovals})` : 'Acompanhar';
    }

    get trackTitle() {
        return this.pendingApprovals > 0 ? `Aguardando aprovação: ${this.pendingApprovals}` : 'Acompanhar';
    }

    get showPagination() {
        return this.totalPages > 1;
    }

    get isFirstPage() {
        return this.isLoading || this.pageNumber <= 1;
    }

    get isLastPage() {
        return this.isLoading || this.pageNumber >= this.totalPages;
    }

    get pageText() {
        const first = (this.pageNumber - 1) * this.pageSize + 1;
        const last = first + this.runs.length - 1;
        return `${first}–${last} de ${this.totalRuns} · Página ${this.pageNumber} de ${this.totalPages}`;
    }

    get hasRuns() {
        return this.runs.length > 0;
    }

    get statusOptions() {
        return [{ label: 'Todos', value: ALL }, ...this.runStatuses];
    }

    get objectOptions() {
        return [{ label: 'Todos', value: ALL }, ...this.runObjects.map((name) => ({ label: name, value: name }))];
    }

    get isFiltered() {
        return Object.values(this.runFilters).some((value) => value !== ALL);
    }

    get isNotFiltered() {
        return !this.isFiltered;
    }

    get showRunFilters() {
        return this.hasRuns || this.isFiltered;
    }

    get noRunsText() {
        return this.isFiltered
            ? 'Nenhuma execução corresponde aos filtros.'
            : 'Nenhuma execução ainda. Salve uma política e simule.';
    }

    handleTabActive(event) {
        this.activeTab = event.target.value;
    }

    async handlePolicyChange(event) {
        this.policyId = event.detail.value;
        this.isDirty = false;
        const policy = this.policies.find((item) => item.Id === this.policyId);
        this.filters = [];
        this.fields = [];
        if (!policy) {
            this.form = this.emptyForm();
            return;
        }
        this.form = {
            name: policy.Name,
            objectApiName: policy.ObjectApiName__c,
            retentionDays: policy.RetentionDays__c,
            batchSize: policy.BatchSize__c
        };
        await this.run(async () => {
            await this.loadFields(policy.ObjectApiName__c);
            this.filters = JSON.parse(policy.FiltersJson__c || '[]').map((filter) => this.withKey(filter));
        });
    }

    handleFormChange(event) {
        this.isDirty = true;
        this.form = { ...this.form, [event.target.name]: event.detail.value };
    }

    async handleObjectChange(event) {
        const objectApiName = event.detail.value;
        this.isDirty = true;
        this.form = { ...this.form, objectApiName };
        this.form = { ...this.form, retentionDays: Math.max(this.form.retentionDays || 0, this.minRetentionDays) };
        this.filters = [];
        this.fields = [];
        await this.run(async () => {
            await this.loadFields(objectApiName);
        });
    }

    async loadFields(objectApiName) {
        this.fields = this.sortByLabel(await getFields({ objectApiName }));
    }

    sortByLabel(options) {
        return [...options].sort((a, b) => a.label.localeCompare(b.label, 'pt-BR'));
    }

    handleAddFilter() {
        this.isDirty = true;
        this.filters = [...this.filters, this.withKey({ field: null, operator: 'eq', value: null })];
    }

    handleRemoveFilter(event) {
        const key = Number(event.currentTarget.dataset.key);
        this.isDirty = true;
        this.filters = this.filters.filter((filter) => filter.key !== key);
    }

    handleFilterChange(event) {
        const key = Number(event.target.dataset.key);
        const change = { [event.target.name]: event.detail.value };
        if (event.target.name === 'field') {
            Object.assign(change, { operator: 'eq', value: null });
        }
        this.isDirty = true;
        this.filters = this.filters.map((filter) => (filter.key === key ? { ...filter, ...change } : filter));
    }

    async handleSave() {
        await this.run(async () => {
            if (await this.save()) {
                this.toast('Política salva.', 'success');
            }
        });
    }

    async handleToggleSchedule() {
        const isEnabled = !this.isScheduled;
        if (isEnabled) {
            const confirmed = await LightningConfirm.open({
                label: 'Ativar execução diária',
                message:
                    `Todos os dias, os registros de ${this.selectedObject?.label} com mais de ` +
                    `${this.form.retentionDays} dias que atendam aos filtros serão excluídos sem nova aprovação. Continuar?`,
                theme: 'warning'
            });
            if (!confirmed) {
                return;
            }
        }
        await this.run(async () => {
            await setSchedule({ policyId: this.policyId, isEnabled });
            this.policies = await getPolicies();
            this.nextScheduledRun = (await getContext()).nextScheduledRun;
            this.refreshOverview();
            this.toast(isEnabled ? 'Execução diária ativada.' : 'Execução diária desativada.', 'success');
        });
    }

    async handleSimulate() {
        await this.run(async () => {
            if (await this.save()) {
                await startDryRun({ policyId: this.policyId });
                // Sem filtros, a nova simulação sempre aparece no topo da lista.
                this.runFilters = NO_RUN_FILTERS;
                this.pageNumber = 1;
                this.activeTab = TAB_TRACK;
                this.toast('Simulação iniciada. Nada será excluído até a aprovação.', 'success');
                await this.refreshRuns();
            }
        });
    }

    handleOpenRecord(event) {
        // Ctrl/Cmd/Shift + clique mantém o comportamento do navegador (nova aba ou janela).
        if (event.ctrlKey || event.metaKey || event.shiftKey) {
            return;
        }
        event.preventDefault();
        this.openRecord(event.currentTarget.dataset.id, event.currentTarget.dataset.object);
    }

    openRecord(recordId, objectApiName) {
        this[NavigationMixin.Navigate]({
            type: 'standard__recordPage',
            attributes: { recordId, objectApiName, actionName: 'view' }
        });
    }

    async handleSample(event) {
        const row = this.findRow(event);
        let records;
        await this.run(async () => {
            records = await getSample({ runId: row.id });
        });
        if (!records) {
            return;
        }
        const title = `Amostra de ${row.name} (${row.object})`;
        const recordId = await PurgeSampleModal.open({
            size: 'large',
            label: title,
            title,
            records: records.map((record) => ({ ...record, url: `/${record.id}` }))
        });
        if (recordId) {
            this.openRecord(recordId, row.object);
        }
    }

    async handleShowApprovers() {
        let approvers;
        await this.run(async () => {
            approvers = await getApprovers();
        });
        if (approvers) {
            await PurgeApproversModal.open({ size: 'medium', label: 'Aprovadores', approvers });
        }
    }

    async handleApprove(event) {
        const row = this.findRow(event);
        const children = this.objects.find((item) => item.value === row.object)?.cascadeChildren ?? [];
        const cascade = children.length ? ` Os registros filhos também serão excluídos: ${children.join(', ')}.` : '';
        const confirmed = await LightningConfirm.open({
            label: 'Confirmar exclusão',
            message: `Excluir ${Number(row.matched).toLocaleString('pt-BR')} registros de ${row.object}?${cascade}`,
            theme: 'error'
        });
        if (confirmed) {
            await this.run(async () => {
                await approveRun({ runId: row.id });
                this.toast('Exclusão iniciada.', 'success');
                await this.refreshRuns();
            });
        }
    }

    async handleCancel(event) {
        const row = this.findRow(event);
        await this.run(async () => {
            await cancelRun({ runId: row.id });
            await this.refreshRuns();
        });
    }

    async handleRunFilterChange(event) {
        this.runFilters = { ...this.runFilters, [event.target.name]: event.detail.value };
        await this.goToPage(1);
    }

    async handleClearRunFilters() {
        this.runFilters = NO_RUN_FILTERS;
        await this.goToPage(1);
    }

    async handlePreviousPage() {
        await this.goToPage(this.pageNumber - 1);
    }

    async handleNextPage() {
        await this.goToPage(this.pageNumber + 1);
    }

    async goToPage(pageNumber) {
        this.pageNumber = pageNumber;
        await this.run(() => this.refreshRuns());
    }

    async handleRefresh() {
        await this.run(() => this.refreshRuns());
    }

    async save() {
        const inputs = [...this.template.querySelectorAll('[data-form]')];
        const isValid = inputs.map((input) => input.reportValidity()).every(Boolean);
        if (!isValid) {
            return false;
        }
        const wasScheduled = this.isScheduled;
        const id = await savePolicy({
            policyId: this.policyId === NEW_POLICY ? null : this.policyId,
            name: this.form.name,
            objectApiName: this.form.objectApiName,
            retentionDays: Number(this.form.retentionDays),
            batchSize: Number(this.form.batchSize),
            filtersJson: JSON.stringify(this.filters.map(({ field, operator, value }) => ({ field, operator, value })))
        });
        this.policies = await getPolicies();
        this.policyId = id;
        this.isDirty = false;
        this.refreshOverview();
        if (wasScheduled && !this.isScheduled) {
            this.toast('A execução diária foi desativada porque a regra mudou.', 'warning');
        }
        return true;
    }

    async refreshRuns() {
        clearTimeout(this.pollTimer);
        this.runsRequest += 1;
        const request = this.runsRequest;
        const { status, origin, object } = this.runFilters;
        const result = await getRuns({
            pageNumber: this.pageNumber,
            status: status === ALL ? null : status,
            objectApiName: object === ALL ? null : object,
            isScheduled: origin === ALL ? null : origin === 'scheduled'
        });
        if (request !== this.runsRequest) {
            // A página ou os filtros mudaram enquanto esta resposta chegava.
            return;
        }
        this.runs = result.runs;
        this.runObjects = result.objects;
        this.pageNumber = result.pageNumber;
        this.pageSize = result.pageSize;
        this.totalPages = result.totalPages;
        this.totalRuns = result.totalRuns;
        this.pendingApprovals = result.pendingApprovals;
        this.refreshOverview();
        if (this.isConnected && this.runs.some((run) => RUNNING.includes(run.Status__c))) {
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            this.pollTimer = setTimeout(() => this.refreshRuns().catch((error) => this.showError(error)), POLL_INTERVAL);
        }
    }

    refreshOverview() {
        this.template.querySelector('c-purge-schedule-overview')?.refresh();
    }

    async run(action) {
        this.isLoading = true;
        try {
            await action();
        } catch (error) {
            this.showError(error);
        } finally {
            this.isLoading = false;
        }
    }

    findRow(event) {
        return this.runRows.find((row) => row.id === event.currentTarget.dataset.id);
    }

    withKey(filter) {
        this.filterKey += 1;
        return { ...filter, key: this.filterKey };
    }

    emptyForm() {
        return { name: '', objectApiName: null, retentionDays: null, batchSize: 200 };
    }

    showError(error) {
        this.toast(error?.body?.message ?? error?.message ?? 'Erro inesperado.', 'error');
    }

    toast(message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title: 'Thanos', message, variant }));
    }
}
