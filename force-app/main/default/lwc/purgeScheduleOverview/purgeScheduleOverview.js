import { LightningElement, api } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import getScheduleOverview from '@salesforce/apex/PurgeController.getScheduleOverview';

const BADGES = {
    Completed: 'slds-theme_success',
    CompletedWithErrors: 'slds-theme_error',
    Failed: 'slds-theme_error'
};

export default class PurgeScheduleOverview extends NavigationMixin(LightningElement) {
    overview;
    errorMessage;

    connectedCallback() {
        this.refresh();
    }

    @api
    async refresh() {
        try {
            this.overview = await getScheduleOverview();
            this.errorMessage = null;
        } catch (error) {
            this.errorMessage = error?.body?.message ?? error?.message ?? 'Erro inesperado.';
        }
    }

    get title() {
        return `Políticas automáticas (${this.overview?.policies.length ?? 0})`;
    }

    get hasPolicies() {
        return this.overview?.policies.length > 0;
    }

    get isEmpty() {
        return this.overview && !this.hasPolicies;
    }

    get timeText() {
        const { dailyHour, timeZone, nextRun } = this.overview;
        if (dailyHour === undefined || dailyHour === null) {
            return 'Horário inválido: nenhuma política será executada até a configuração ser corrigida.';
        }
        const next = nextRun
            ? ` Próxima execução: ${new Date(nextRun).toLocaleString('pt-BR', { dateStyle: 'short', timeStyle: 'short' })}.`
            : '';
        return `Todos os dias às ${String(dailyHour).padStart(2, '0')}:00 (${timeZone}).${next}`;
    }

    get rows() {
        return this.overview.policies.map((policy) => ({
            ...policy,
            url: `/${policy.id}`,
            retention: `Mais de ${policy.retentionDays} dias`,
            lastRunUrl: `/${policy.lastRunId}`,
            badgeClass: BADGES[policy.lastRunStatus]
        }));
    }

    handleOpenRecord(event) {
        // Ctrl/Cmd/Shift + clique mantém o comportamento do navegador (nova aba ou janela).
        if (event.ctrlKey || event.metaKey || event.shiftKey) {
            return;
        }
        event.preventDefault();
        const { id, object } = event.currentTarget.dataset;
        this[NavigationMixin.Navigate]({
            type: 'standard__recordPage',
            attributes: { recordId: id, objectApiName: object, actionName: 'view' }
        });
    }
}
