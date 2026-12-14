import { LightningElement, api, wire } from "lwc";
import { getRecord, getFieldValue } from "lightning/uiRecordApi";
import CASE_CATEGORY_FIELD from "@salesforce/schema/Case.Case_Category__c";
import searchKnowledgeArticles from "@salesforce/apex/CaseSupportService.searchKnowledgeArticles";

const FIELDS = [CASE_CATEGORY_FIELD];

export default class CaseKnowledgeSidebar extends LightningElement {
  @api recordId;
  searchKey = "";
  caseCategory = "";
  filterByCategory = true;
  expandedId = null;
  rawArticles = [];
  errorMessage = "";

  @wire(getRecord, { recordId: "$recordId", fields: FIELDS })
  wiredCase({ data }) {
    if (data) {
      this.caseCategory = getFieldValue(data, CASE_CATEGORY_FIELD) || "";
    }
  }

  get activeCategoryParam() {
    return this.filterByCategory && this.caseCategory ? this.caseCategory : "";
  }

  get filterToggleLabel() {
    return this.filterByCategory ? "Show All" : this.caseCategory;
  }

  @wire(searchKnowledgeArticles, {
    searchKey: "$searchKey",
    caseCategory: "$activeCategoryParam"
  })
  wiredArticles({ data, error }) {
    if (data) {
      this.rawArticles = data;
      this.errorMessage = "";
    } else if (error) {
      this.rawArticles = [];
      this.errorMessage =
        error?.body?.message || "Unable to load Knowledge articles.";
    }
  }

  get articles() {
    return (this.rawArticles || []).map((art) => ({
      ...art,
      isExpanded: art.id === this.expandedId
    }));
  }

  handleSearchChange(event) {
    this.searchKey = event.detail.value || "";
  }

  handleToggleCategoryFilter() {
    this.filterByCategory = !this.filterByCategory;
  }

  handleSelectArticle(event) {
    const chosenId = event.currentTarget.dataset.id;
    this.expandedId = this.expandedId === chosenId ? null : chosenId;
  }

  handleCopySummary(event) {
    const chosenId = event.currentTarget.dataset.id;
    const match = (this.rawArticles || []).find((a) => a.id === chosenId);
    if (match && navigator?.clipboard?.writeText) {
      navigator.clipboard.writeText(`${match.title}\n${match.summary || ""}`);
    }
  }
}
